//! The settings store: one serialized owner of every read-modify-write, for
//! the setup screen, the warm clock cache, placement and practice records.
//!
//! A file that cannot be read is never overwritten. One that is locked or
//! refused leaves the session *blocked*: edits work and are remembered, nothing
//! is written, and once the file reads again the edits go on top of what it
//! holds. One that is damaged is first kept as `.bad`, then the last good copy
//! (`.bak`) takes its place.

use std::{
    collections::{BTreeMap, BTreeSet, HashSet, VecDeque},
    env, fs,
    io::{self, Read, Write},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering},
        Arc, Condvar, Mutex, MutexGuard, PoisonError, Weak,
    },
    thread,
    time::Duration,
};

use serde_json::{json, Map, Value};
use tauri::{AppHandle, Manager};

use nanaho_core::{
    offset_in_range, parse_battle_time, practice::REPORT_LEN as PRACTICE_REPORT_LEN,
    sanitize_calibration_ms, sanitize_offset_layout, sanitize_offset_tags, sync::WarmCache,
    RhythmConfig, MAX_OFFSETS,
};

use crate::{
    dto::{
        Appearance, ErrorCode, LocaleTag, MascotPatch, MascotPrefs, MascotTopic, OrderPrefs,
        PracticePatch, PracticePatchAck, PracticeRecords, PreviewField, PreviewValues,
        SettingsPersistence, SettingsPreview, SettingsSnapshot, SizeKey, StoredLook, SyncRegion,
        ThemeKey,
    },
    events::{self, Push},
    migration::{self, Damage, Seed, COORDINATE_LIMIT, MAX_FILE_BYTES, MAX_PLACES},
    HostResult,
};

// ------------------------------------------------------------------- model

/// Everything the file holds.
#[derive(Clone, Debug, PartialEq)]
pub struct Settings {
    pub battle_time: String,
    pub overlay_size: SizeKey,
    pub overlay_scale: u32,
    pub locale: LocaleTag,
    pub theme: ThemeKey,
    pub advanced_mode_enabled: bool,
    pub offsets_ms: Vec<i32>,
    pub calibration_ms: i32,
    pub overlay_fps: u32,
    pub show_ms: bool,
    pub sync_region: SyncRegion,
    pub look: StoredLook,
    pub offset_layout: i32,
    pub offset_tags: i32,
    pub rhythm: RhythmConfig,
    pub mascot: MascotPrefs,
    pub wizard_seen: String,
    pub wizard_upgrade: bool,
    pub offset_cache: Option<WarmCache>,
    /// As stored: `migration::order_prefs` reads it.
    pub order_tracker: Option<Value>,
    pub practice: PracticeRecords,
    pub placement: Placement,
    /// Keys this version does not know, kept for the one that does.
    pub extra: Map<String, Value>,
}

/// Where the overlay was put. `places` has one entry per backend and monitor,
/// under a key only `placement.rs` interprets, and `monitor` names the one in
/// use: without an entry of its own it stands at its default.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Placement {
    pub monitor: Option<String>,
    pub places: BTreeMap<String, Place>,
    pub locked: bool,
    /// The legacy Linux position, kept until the next move or reset.
    pub legacy: Option<LegacyPosition>,
}

impl Placement {
    pub fn active(&self) -> Option<&Place> {
        self.places.get(self.monitor.as_ref()?)
    }
}

/// Logical offsets of the box's top centre from the top left of the work area.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Place {
    pub x: f64,
    pub y: f64,
    /// The work area and scale it was put on: left, top, width, height.
    pub work_area: Option<[f64; 4]>,
    pub scale: Option<f64>,
}

impl Place {
    /// Without the parts that describe no real monitor.
    pub(crate) fn checked(self) -> Self {
        let sane = |v: f64| v.abs() <= COORDINATE_LIMIT;
        Place {
            work_area: self
                .work_area
                .filter(|a| a.iter().all(|v| sane(*v)) && a[2] >= 1.0 && a[3] >= 1.0),
            scale: self.scale.filter(|s| (0.1..=16.0).contains(s)),
            ..self
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LegacyPosition {
    pub mode: String,
    pub x: i32,
    pub y: i32,
}

/// One change of the placement; monitor, place and lock always go together.
#[derive(Clone, Debug, PartialEq)]
pub enum PlacementEdit {
    /// The user put the overlay here.
    Move {
        monitor: String,
        place: Place,
    },
    /// Back to this monitor's default.
    Reset {
        monitor: String,
    },
    Lock(bool),
}

impl Settings {
    /// What a first run starts with.
    pub fn first_run(seed: &Seed) -> Self {
        Settings {
            locale: seed.locale,
            ..Settings::reset(seed)
        }
    }

    /// Defaults for a file that was there and is lost.
    fn reset(seed: &Seed) -> Self {
        Settings {
            wizard_upgrade: false,
            ..migration::read(Map::new(), seed)
        }
    }

    /// The file's object.
    pub fn document(&self) -> Map<String, Value> {
        let mut map = self.extra.clone();
        let mut put = |key: &str, value: Value| map.insert(key.to_owned(), value);
        put("battle_time", json!(self.battle_time));
        put("overlay_size", json!(self.overlay_size));
        put("overlay_scale", json!(self.overlay_scale));
        put("locale", json!(self.locale));
        put("theme", json!(self.theme));
        put("advanced_mode_enabled", json!(self.advanced_mode_enabled));
        put("offsets_ms", json!(self.offsets_ms));
        put("calibration_ms", json!(self.calibration_ms));
        put("overlay_fps", json!(self.overlay_fps));
        put("show_ms", json!(self.show_ms));
        put("sync_region", json!(self.sync_region));
        put("appearance", json!({ "overlay": self.look }));
        put("offset_layout", json!(self.offset_layout));
        put("offset_tags", json!(self.offset_tags));
        put(
            "rhythm",
            Value::Object(migration::rhythm_to_fields(&self.rhythm)),
        );
        put("mascot", json!(self.mascot));
        put("wizard_seen", json!(self.wizard_seen));
        put("wizard_upgrade", json!(self.wizard_upgrade));
        if let Some(cache) = &self.offset_cache {
            put(
                "offset_cache",
                json!({
                    "offset_ms": cache.offset_ms,
                    "uncertainty_ms": cache.uncertainty_ms,
                    "drift_ppm": cache.drift_ppm,
                    "wallclock_at_save_utc_ms": cache.saved_wall_ms,
                }),
            );
        }
        if let Some(tracker) = &self.order_tracker {
            put("order_tracker", tracker.clone());
        }
        let practice: Map<String, Value> = [
            ("preferences", &self.practice.preferences),
            ("history", &self.practice.history),
            ("timer_spot", &self.practice.timer_spot),
        ]
        .into_iter()
        .filter_map(|(key, record)| Some((key.to_owned(), record.clone()?)))
        .collect();
        if !practice.is_empty() {
            put("practice", Value::Object(practice));
        }
        let placement = &self.placement;
        put("overlay_locked", json!(placement.locked));
        if let Some(monitor) = &placement.monitor {
            put("overlay_monitor", json!(monitor));
        }
        if let Some(place) = placement.active() {
            put("overlay_x", json!(place.x));
            put("overlay_y", json!(place.y));
        }
        if !placement.places.is_empty() {
            let places = placement.places.iter().map(|(key, place)| {
                let mut fields = json!({ "x": place.x, "y": place.y });
                if let Some(area) = place.work_area {
                    fields["workArea"] = json!(area);
                }
                if let Some(scale) = place.scale {
                    fields["scale"] = json!(scale);
                }
                (key.clone(), fields)
            });
            put("overlay_positions", Value::Object(places.collect()));
        }
        if let Some(LegacyPosition { mode, x, y }) = &placement.legacy {
            put("overlay_position", json!({ "mode": mode, "x": x, "y": y }));
        }
        map
    }

    pub fn snapshot(&self, revision: u64) -> SettingsSnapshot {
        SettingsSnapshot {
            revision,
            battle_time: self.battle_time.clone(),
            overlay_size: self.overlay_size,
            overlay_scale: self.overlay_scale,
            locale: self.locale,
            theme: self.theme,
            advanced_mode_enabled: self.advanced_mode_enabled,
            offsets_ms: self.offsets_ms.clone(),
            calibration_ms: self.calibration_ms,
            overlay_fps: self.overlay_fps,
            show_ms: self.show_ms,
            sync_region: self.sync_region,
            order_tracker: self.order_tracker.clone().unwrap_or(Value::Null),
            appearance: Appearance {
                overlay: self.look.clone(),
            },
            offset_layout: self.offset_layout,
            offset_tags: self.offset_tags,
            rhythm: migration::rhythm_to_fields(&self.rhythm),
            mascot: self.mascot.clone(),
            wizard_seen: self.wizard_seen.clone(),
            wizard_upgrade: self.wizard_upgrade,
            active_draft_fields: Vec::new(),
        }
    }
}

// ------------------------------------------------------------------- edits

/// One edit as the page sent it. Numbers stay as received: the store checks
/// them and sanitizes through the core.
#[derive(Clone, Debug, PartialEq)]
pub enum Patch {
    BattleTime(String),
    Locale(LocaleTag),
    Theme(ThemeKey),
    SyncRegion(SyncRegion),
    AdvancedMode(bool),
    Offsets(Vec<f64>),
    OverlayFps(f64),
    ShowMs(bool),
    OffsetLayout(f64),
    OffsetTags(f64),
    Mascot(MascotPatch),
    MascotSeen(MascotTopic),
    WizardSeen(String),
    OverlayScale(f64),
    Calibration(f64),
    Appearance(StoredLook),
    Rhythm(Map<String, Value>),
    OrderPrefs(OrderPrefs),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Commit {
    Store,
    /// Store, ending the gesture that led here.
    Gesture {
        gesture: Option<String>,
        seq: Option<u64>,
    },
    /// Show on the live surfaces only.
    Preview {
        gesture: Option<String>,
        seq: Option<u64>,
    },
}

/// A checked change, ready to make on whatever the settings are by then.
#[derive(Clone, Debug, PartialEq)]
pub enum Edit {
    BattleTime(String),
    Locale(LocaleTag),
    Theme(ThemeKey),
    SyncRegion(SyncRegion),
    AdvancedMode(bool),
    Offsets(Vec<i32>),
    OverlayFps(u32),
    ShowMs(bool),
    OffsetLayout(i32),
    OffsetTags(i32),
    MascotShown(bool),
    MascotVoice(bool),
    MascotSeen(MascotTopic),
    WizardSeen(String),
    OverlayScale(u32),
    Calibration(i32),
    Look(StoredLook),
    Rhythm(RhythmConfig),
    OrderPrefs(OrderPrefs),
    OffsetCache(WarmCache),
    Placement(PlacementEdit),
    PracticePatch(PracticePatch),
    PracticePending(PendingPractice),
}

#[derive(Clone, Debug, PartialEq)]
enum HistoryOp {
    Import(Vec<Value>),
    Append(Vec<Value>),
}

/// While the file is blocked, keep only the latest value for each Practice
/// preference (up to five) and the latest timer position. To bound memory,
/// combine consecutive operations of the same kind within the history limit
/// without reordering imports and appends.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct PendingPractice {
    preferences: Map<String, Value>,
    timer_spot: Option<Option<Value>>,
    cleared_history: bool,
    history_ops: Vec<HistoryOp>,
}

fn append_round_capped(target: &mut Vec<Value>, row: Value) {
    if let Some(id) = round_id(&row) {
        if target.iter().any(|r| round_id(r) == Some(id)) {
            return;
        }
    }
    target.push(row);
    let extra = target.len().saturating_sub(MAX_PRACTICE_ROUNDS);
    target.drain(..extra);
}

fn merge_import_rows(existing: Vec<Value>, incoming: &[Value]) -> Vec<Value> {
    let mut known_ids: HashSet<String> = existing
        .iter()
        .filter_map(|row| round_id(row).map(str::to_owned))
        .collect();
    let mut known_content: HashSet<String> = existing.iter().map(round_content_key).collect();
    let mut merged = existing;
    for row in incoming {
        let id_known = round_id(row).is_some_and(|id| known_ids.contains(id));
        let content = round_content_key(row);
        if id_known || known_content.contains(&content) {
            continue;
        }
        if let Some(id) = round_id(row) {
            known_ids.insert(id.to_owned());
        }
        known_content.insert(content);
        merged.push(row.clone());
    }
    merged.sort_by_key(|row| row.get("at").and_then(Value::as_i64).unwrap_or(0));
    let extra = merged.len().saturating_sub(MAX_PRACTICE_ROUNDS);
    merged.drain(..extra);
    merged
}

const MAX_HISTORY_OPS: usize = 16;

impl PendingPractice {
    fn round_count(&self) -> usize {
        self.history_ops
            .iter()
            .map(|op| match op {
                HistoryOp::Import(rows) | HistoryOp::Append(rows) => rows.len(),
            })
            .sum()
    }

    fn has_round_id(&self, id: &str) -> bool {
        self.history_ops.iter().any(|op| match op {
            HistoryOp::Import(rows) | HistoryOp::Append(rows) => {
                rows.iter().any(|row| round_id(row) == Some(id))
            }
        })
    }

    fn bound_ops(&mut self) {
        while self.history_ops.len() > MAX_HISTORY_OPS {
            let first = self.history_ops.remove(0);
            let second = self.history_ops.remove(0);
            let combined = match (first, second) {
                (HistoryOp::Import(a), HistoryOp::Import(b)) => {
                    HistoryOp::Import(merge_import_rows(a, &b))
                }
                (HistoryOp::Append(mut a), HistoryOp::Append(b)) => {
                    for row in b {
                        append_round_capped(&mut a, row);
                    }
                    HistoryOp::Append(a)
                }
                (HistoryOp::Append(a), HistoryOp::Import(b))
                | (HistoryOp::Import(a), HistoryOp::Append(b)) => {
                    HistoryOp::Import(merge_import_rows(a, &b))
                }
            };
            self.history_ops.insert(0, combined);
        }
    }

    fn fold(&mut self, patch: &PracticePatch) {
        match patch {
            PracticePatch::Preferences { preferences } => {
                for (k, v) in preferences {
                    self.preferences.insert(k.clone(), v.clone());
                }
            }
            PracticePatch::TimerSpot { spot } => {
                self.timer_spot = Some(spot.clone());
            }
            PracticePatch::ClearHistory {} => {
                self.cleared_history = true;
                self.history_ops.clear();
            }
            PracticePatch::AppendRound { id, round } => {
                if self.has_round_id(id) {
                    return;
                }
                if let Some(HistoryOp::Append(rows)) = self.history_ops.last_mut() {
                    append_round_capped(rows, round.clone());
                } else {
                    self.history_ops
                        .push(HistoryOp::Append(vec![round.clone()]));
                }
                if matches!(
                    self.history_ops.last(),
                    Some(HistoryOp::Append(rows)) if rows.len() >= MAX_PRACTICE_ROUNDS
                ) {
                    self.cleared_history = true;
                    let keep = self.history_ops.len() - 1;
                    self.history_ops.drain(..keep);
                }
                self.bound_ops();
            }
            PracticePatch::Import {
                preferences,
                history,
                timer_spot,
            } => {
                if let Some(fields) = preferences {
                    for (k, v) in fields {
                        self.preferences.insert(k.clone(), v.clone());
                    }
                }
                if let Some(spot) = timer_spot {
                    self.timer_spot = Some(Some(spot.clone()));
                }
                if let Some(incoming) = history {
                    if let Some(HistoryOp::Import(rows)) = self.history_ops.last_mut() {
                        let prev = std::mem::take(rows);
                        *rows = merge_import_rows(prev, incoming);
                    } else {
                        self.history_ops
                            .push(HistoryOp::Import(merge_import_rows(Vec::new(), incoming)));
                    }
                    self.bound_ops();
                }
            }
        }
    }

    fn apply(&self, practice: &mut PracticeRecords) {
        if !self.preferences.is_empty() {
            merge_practice_prefs(&mut practice.preferences, &self.preferences);
        }
        if let Some(spot) = &self.timer_spot {
            practice.timer_spot = spot.clone();
        }
        if self.cleared_history || !self.history_ops.is_empty() {
            let mut merged = if self.cleared_history {
                Vec::new()
            } else {
                match practice.history.take() {
                    Some(Value::Array(rows)) => rows,
                    _ => Vec::new(),
                }
            };
            for op in &self.history_ops {
                match op {
                    HistoryOp::Import(rows) => {
                        merged = merge_import_rows(merged, rows);
                    }
                    HistoryOp::Append(rows) => {
                        for row in rows {
                            append_round_capped(&mut merged, row.clone());
                        }
                    }
                }
            }
            practice.history = Some(Value::Array(merged));
        }
    }
}

/// A round is one row; the page keeps this many too (`store.ts`).
const MAX_PRACTICE_ROUNDS: usize = 200;
const MAX_PRACTICE_BYTES: usize = 256 * 1024;
const MAX_RECENT_ORDERS: usize = 32;
const MAX_SAFE_INT: i64 = 9_007_199_254_740_991;
const MAX_ROUND_AT: i64 = 8_640_000_000_000_000;
const MAX_ROUND_ID: usize = 64;
const PRACTICE_LENGTHS: &[i64] = &[2, 3, 5];
const PRACTICE_EFFECTS_MAX: i64 = 3;

fn whole(value: f64) -> HostResult<i64> {
    // The bound keeps the cast exact.
    if value.fract() == 0.0 && value.abs() < 9e15 {
        Ok(value as i64)
    } else {
        Err(ErrorCode::InvalidValue)
    }
}

/// The edits a patch stands for, or why it is refused as a whole. Stricter
/// than the file's readers: a page can be told.
fn check(patch: Patch) -> HostResult<Vec<Edit>> {
    let selector = |value: f64, sanitize: fn(i64) -> i64| {
        i32::try_from(sanitize(whole(value)?)).map_err(|_| ErrorCode::InvalidValue)
    };
    Ok(vec![match patch {
        Patch::BattleTime(text) => {
            let time = parse_battle_time(&text).map_err(|_| ErrorCode::InvalidBattleTime)?;
            Edit::BattleTime(time.to_text().as_str().to_owned())
        }
        Patch::Locale(v) => Edit::Locale(v),
        Patch::Theme(v) => Edit::Theme(v),
        Patch::SyncRegion(v) => Edit::SyncRegion(v),
        Patch::AdvancedMode(v) => Edit::AdvancedMode(v),
        Patch::Offsets(values) => {
            if values.len() > MAX_OFFSETS {
                return Err(ErrorCode::OffsetInvalid);
            }
            let offset = |value: f64| {
                let ms = whole(value).ok().filter(|ms| offset_in_range(*ms))?;
                i32::try_from(ms).ok()
            };
            let offsets: Option<Vec<i32>> = values.into_iter().map(offset).collect();
            Edit::Offsets(offsets.ok_or(ErrorCode::OffsetInvalid)?)
        }
        Patch::OverlayFps(value) if value.is_finite() => {
            Edit::OverlayFps(migration::overlay_fps(Some(&json!(value))))
        }
        Patch::ShowMs(v) => Edit::ShowMs(v),
        Patch::OffsetLayout(v) => Edit::OffsetLayout(selector(v, sanitize_offset_layout)?),
        Patch::OffsetTags(v) => Edit::OffsetTags(selector(v, sanitize_offset_tags)?),
        Patch::Mascot(MascotPatch { shown, voice }) => {
            return Ok([shown.map(Edit::MascotShown), voice.map(Edit::MascotVoice)]
                .into_iter()
                .flatten()
                .collect());
        }
        Patch::MascotSeen(topic) => Edit::MascotSeen(topic),
        Patch::WizardSeen(version) if migration::is_wizard_version(&version) => {
            Edit::WizardSeen(version)
        }
        Patch::OverlayScale(value) => Edit::OverlayScale(whole(value)?.clamp(
            migration::OVERLAY_SCALE_MIN.into(),
            migration::OVERLAY_SCALE_MAX.into(),
        ) as u32),
        Patch::Calibration(value) if value.is_finite() => Edit::Calibration(
            i32::try_from(sanitize_calibration_ms(value)).map_err(|_| ErrorCode::InvalidValue)?,
        ),
        Patch::Appearance(look) => Edit::Look(migration::sanitize_look(&look)),
        Patch::Rhythm(fields) => Edit::Rhythm(migration::rhythm_fields(&fields)),
        Patch::OrderPrefs(prefs) => {
            let mut prefs = migration::order_prefs(&json!(prefs));
            prefs.us.recent.truncate(MAX_RECENT_ORDERS);
            prefs.enemy.recent.truncate(MAX_RECENT_ORDERS);
            Edit::OrderPrefs(prefs)
        }
        Patch::OverlayFps(_) | Patch::Calibration(_) | Patch::WizardSeen(_) => {
            return Err(ErrorCode::InvalidValue);
        }
    }])
}

fn check_placement(edit: PlacementEdit) -> HostResult<Edit> {
    let sane = |v: f64| v.abs() <= COORDINATE_LIMIT;
    let edit = match edit {
        PlacementEdit::Move { monitor, place }
            if migration::is_monitor_key(&monitor) && sane(place.x) && sane(place.y) =>
        {
            PlacementEdit::Move {
                monitor,
                place: place.checked(),
            }
        }
        PlacementEdit::Reset { monitor } if migration::is_monitor_key(&monitor) => {
            PlacementEdit::Reset { monitor }
        }
        PlacementEdit::Lock(locked) => PlacementEdit::Lock(locked),
        PlacementEdit::Move { .. } | PlacementEdit::Reset { .. } => {
            return Err(ErrorCode::InvalidValue)
        }
    };
    Ok(Edit::Placement(edit))
}

fn safe_int(value: &Value, min: i64, max: i64) -> Option<i64> {
    value.as_i64().filter(|&n| (min..=max).contains(&n))
}

fn check_practice_round_id(id: &str) -> HostResult<()> {
    if id.is_empty() || id.len() > MAX_ROUND_ID {
        return Err(ErrorCode::InvalidValue);
    }
    Ok(())
}

fn check_practice_prefs(fields: Map<String, Value>) -> HostResult<Map<String, Value>> {
    for (key, value) in &fields {
        let valid = match key.as_str() {
            "minutes" => value
                .as_i64()
                .is_some_and(|n| PRACTICE_LENGTHS.contains(&n)),
            "effects" => safe_int(value, 0, PRACTICE_EFFECTS_MAX).is_some(),
            "cooldown" | "introSeen" => value.is_boolean(),
            "reduced" => value.is_boolean() || value.is_null(),
            _ => false,
        };
        if !valid {
            return Err(ErrorCode::InvalidValue);
        }
    }
    Ok(fields)
}

fn check_practice_round(value: Value, id: Option<&str>) -> HostResult<Value> {
    let Value::Object(mut map) = value else {
        return Err(ErrorCode::InvalidValue);
    };
    for key in map.keys() {
        if !matches!(
            key.as_str(),
            "at" | "min" | "fx" | "cd" | "ws" | "we" | "cal" | "r" | "id"
        ) {
            return Err(ErrorCode::InvalidValue);
        }
    }
    let at = map
        .get("at")
        .and_then(|v| safe_int(v, 0, MAX_ROUND_AT))
        .ok_or(ErrorCode::InvalidValue)?;
    let min = map
        .get("min")
        .and_then(Value::as_i64)
        .filter(|n| PRACTICE_LENGTHS.contains(n))
        .ok_or(ErrorCode::InvalidValue)?;
    let fx = map
        .get("fx")
        .and_then(|v| safe_int(v, 0, PRACTICE_EFFECTS_MAX))
        .ok_or(ErrorCode::InvalidValue)?;
    let cd = map
        .get("cd")
        .and_then(Value::as_bool)
        .ok_or(ErrorCode::InvalidValue)?;
    let ws = map
        .get("ws")
        .and_then(|v| safe_int(v, -MAX_SAFE_INT, MAX_SAFE_INT))
        .ok_or(ErrorCode::InvalidValue)?;
    let we = map
        .get("we")
        .and_then(|v| safe_int(v, -MAX_SAFE_INT, MAX_SAFE_INT))
        .ok_or(ErrorCode::InvalidValue)?;
    let cal = map
        .get("cal")
        .and_then(|v| safe_int(v, -MAX_SAFE_INT, MAX_SAFE_INT))
        .ok_or(ErrorCode::InvalidValue)?;
    let r = map
        .get("r")
        .and_then(Value::as_array)
        .filter(|items| items.len() == PRACTICE_REPORT_LEN)
        .ok_or(ErrorCode::InvalidValue)?;
    let r: Vec<i64> = r
        .iter()
        .map(|v| safe_int(v, -MAX_SAFE_INT, MAX_SAFE_INT))
        .collect::<Option<Vec<_>>>()
        .ok_or(ErrorCode::InvalidValue)?;
    if r[0] <= 0 {
        return Err(ErrorCode::InvalidValue);
    }
    let round_id = match (id, map.remove("id")) {
        (Some(expected), Some(Value::String(given))) if given == expected => {
            check_practice_round_id(&given)?;
            Some(given)
        }
        (Some(expected), None) => {
            check_practice_round_id(expected)?;
            Some(expected.to_owned())
        }
        (None, Some(Value::String(given))) => {
            check_practice_round_id(&given)?;
            Some(given)
        }
        (None, None) => None,
        _ => return Err(ErrorCode::InvalidValue),
    };
    let mut out = Map::new();
    out.insert("at".to_owned(), json!(at));
    out.insert("min".to_owned(), json!(min));
    out.insert("fx".to_owned(), json!(fx));
    out.insert("cd".to_owned(), json!(cd));
    out.insert("ws".to_owned(), json!(ws));
    out.insert("we".to_owned(), json!(we));
    out.insert("cal".to_owned(), json!(cal));
    out.insert("r".to_owned(), json!(r));
    if let Some(round_id) = round_id {
        out.insert("id".to_owned(), Value::String(round_id));
    }
    Ok(Value::Object(out))
}

fn check_practice_spot(spot: Option<Value>) -> HostResult<Option<Value>> {
    let Some(value) = spot else {
        return Ok(None);
    };
    if value.is_null() {
        return Ok(None);
    }
    let Value::Object(map) = value else {
        return Err(ErrorCode::InvalidValue);
    };
    for key in map.keys() {
        if !matches!(key.as_str(), "x" | "y" | "w") {
            return Err(ErrorCode::InvalidValue);
        }
    }
    let axis = |key: &str| {
        map.get(key)
            .and_then(Value::as_f64)
            .filter(|v| v.is_finite() && v.abs() <= COORDINATE_LIMIT)
            .map(|v| v.round() as i64)
            .ok_or(ErrorCode::InvalidValue)
    };
    let x = axis("x")?;
    let y = axis("y")?;
    let mut out = Map::new();
    out.insert("x".to_owned(), json!(x));
    out.insert("y".to_owned(), json!(y));
    if let Some(w_val) = map.get("w") {
        if !w_val.is_null() {
            let w = w_val
                .as_f64()
                .filter(|v| v.is_finite() && (1.0..=COORDINATE_LIMIT).contains(v))
                .map(|v| v.round() as i64)
                .ok_or(ErrorCode::InvalidValue)?;
            out.insert("w".to_owned(), json!(w));
        }
    }
    Ok(Some(Value::Object(out)))
}

fn check_practice_payload(value: &Value) -> HostResult<()> {
    // It must also come back out of the file, inside two more objects.
    let text = migration::write(&Map::from_iter([("practice".to_owned(), value.clone())]));
    if text.len() > MAX_PRACTICE_BYTES
        || nesting(value) + 2 > migration::MAX_DEPTH
        || migration::parse(text.as_bytes()).is_err()
    {
        return Err(ErrorCode::InvalidValue);
    }
    Ok(())
}

/// Strictly validate an incremental Practice patch before accepting it.
pub fn check_practice_patch(patch: PracticePatch) -> HostResult<PracticePatch> {
    let checked = match patch {
        PracticePatch::Preferences { preferences } => {
            let prefs = check_practice_prefs(preferences)?;
            check_practice_payload(&Value::Object(prefs.clone()))?;
            PracticePatch::Preferences { preferences: prefs }
        }
        PracticePatch::AppendRound { id, round } => {
            check_practice_round_id(&id)?;
            let round = check_practice_round(round, Some(&id))?;
            check_practice_payload(&round)?;
            PracticePatch::AppendRound { id, round }
        }
        PracticePatch::ClearHistory {} => PracticePatch::ClearHistory {},
        PracticePatch::TimerSpot { spot } => {
            let spot = check_practice_spot(spot)?;
            if let Some(value) = &spot {
                check_practice_payload(value)?;
            }
            PracticePatch::TimerSpot { spot }
        }
        PracticePatch::Import {
            preferences,
            history,
            timer_spot,
        } => {
            if preferences.is_none() && history.is_none() && timer_spot.is_none() {
                return Err(ErrorCode::InvalidValue);
            }
            let preferences = preferences.map(check_practice_prefs).transpose()?;
            let history = history
                .map(|rows| {
                    rows.into_iter()
                        .map(|row| check_practice_round(row, None))
                        .collect::<HostResult<Vec<_>>>()
                })
                .transpose()?;
            let timer_spot = match timer_spot {
                Some(raw) => Some(check_practice_spot(Some(raw))?.ok_or(ErrorCode::InvalidValue)?),
                None => None,
            };
            let check = json!({
                "preferences": preferences,
                "history": history,
                "timer_spot": timer_spot,
            });
            check_practice_payload(&check)?;
            PracticePatch::Import {
                preferences,
                history,
                timer_spot,
            }
        }
    };
    Ok(checked)
}

fn round_id(value: &Value) -> Option<&str> {
    value.get("id").and_then(Value::as_str)
}

fn round_content_key(value: &Value) -> String {
    let Some(map) = value.as_object() else {
        return value.to_string();
    };
    let mut clean = Map::new();
    for key in ["at", "min", "fx", "cd", "ws", "we", "cal", "r"] {
        if let Some(v) = map.get(key) {
            clean.insert(key.to_owned(), v.clone());
        }
    }
    Value::Object(clean).to_string()
}

fn merge_practice_prefs(slot: &mut Option<Value>, fields: &Map<String, Value>) {
    let mut map = match slot.take() {
        Some(Value::Object(existing)) => existing,
        _ => Map::new(),
    };
    for (key, value) in fields {
        map.insert(key.clone(), value.clone());
    }
    *slot = Some(Value::Object(map));
}

fn apply_practice_patch(practice: &mut PracticeRecords, patch: &PracticePatch) -> usize {
    match patch {
        PracticePatch::Preferences { preferences } => {
            merge_practice_prefs(&mut practice.preferences, preferences);
            0
        }
        PracticePatch::AppendRound { id, round } => {
            let mut rows = match practice.history.take() {
                Some(Value::Array(existing)) => existing,
                _ => Vec::new(),
            };
            let duplicate = rows.iter().any(|row| round_id(row) == Some(id.as_str()));
            if !duplicate {
                rows.push(round.clone());
                let extra = rows.len().saturating_sub(MAX_PRACTICE_ROUNDS);
                rows.drain(..extra);
            }
            practice.history = Some(Value::Array(rows));
            usize::from(!duplicate)
        }
        PracticePatch::ClearHistory {} => {
            practice.history = Some(Value::Array(Vec::new()));
            0
        }
        PracticePatch::TimerSpot { spot } => {
            practice.timer_spot = spot.clone();
            0
        }
        PracticePatch::Import {
            preferences,
            history,
            timer_spot,
        } => {
            if let Some(fields) = preferences {
                merge_practice_prefs(&mut practice.preferences, fields);
            }
            if let Some(spot) = timer_spot {
                practice.timer_spot = Some(spot.clone());
            }
            let Some(incoming) = history else {
                return 0;
            };
            let existing = match practice.history.take() {
                Some(Value::Array(rows)) => rows,
                _ => Vec::new(),
            };
            let mut known_ids: HashSet<String> = existing
                .iter()
                .filter_map(|row| round_id(row).map(str::to_owned))
                .collect();
            let mut known_content: HashSet<String> =
                existing.iter().map(round_content_key).collect();
            let mut merged: Vec<(bool, Value)> =
                existing.into_iter().map(|row| (false, row)).collect();
            for row in incoming {
                let id_known = round_id(row).is_some_and(|id| known_ids.contains(id));
                let content = round_content_key(row);
                if id_known || known_content.contains(&content) {
                    continue;
                }
                if let Some(id) = round_id(row) {
                    known_ids.insert(id.to_owned());
                }
                known_content.insert(content);
                merged.push((true, row.clone()));
            }
            merged.sort_by_key(|(_, row)| row.get("at").and_then(Value::as_i64).unwrap_or(0));
            let extra = merged.len().saturating_sub(MAX_PRACTICE_ROUNDS);
            merged.drain(..extra);
            let added = merged.iter().filter(|(is_new, _)| *is_new).count();
            practice.history = Some(Value::Array(
                merged.into_iter().map(|(_, row)| row).collect(),
            ));
            added
        }
    }
}

fn nesting(value: &Value) -> usize {
    match value {
        Value::Array(items) => 1 + items.iter().map(nesting).max().unwrap_or(0),
        Value::Object(map) => 1 + map.values().map(nesting).max().unwrap_or(0),
        _ => 0,
    }
}

impl Edit {
    pub fn apply(&self, to: &mut Settings) {
        match self.clone() {
            Edit::BattleTime(v) => to.battle_time = v,
            Edit::Locale(v) => to.locale = v,
            Edit::Theme(v) => to.theme = v,
            Edit::SyncRegion(v) => to.sync_region = v,
            Edit::AdvancedMode(v) => to.advanced_mode_enabled = v,
            Edit::Offsets(v) => to.offsets_ms = v,
            Edit::OverlayFps(v) => to.overlay_fps = v,
            Edit::ShowMs(v) => to.show_ms = v,
            Edit::OffsetLayout(v) => to.offset_layout = v,
            Edit::OffsetTags(v) => to.offset_tags = v,
            Edit::MascotShown(v) => to.mascot.shown = v,
            Edit::MascotVoice(v) => to.mascot.voice = v,
            Edit::MascotSeen(topic) => {
                if !to.mascot.seen.contains(&topic) {
                    to.mascot.seen.push(topic);
                }
            }
            Edit::WizardSeen(v) => to.wizard_seen = v,
            Edit::OverlayScale(v) => to.overlay_scale = v,
            Edit::Calibration(v) => to.calibration_ms = v,
            Edit::Look(v) => to.look = v,
            Edit::Rhythm(v) => to.rhythm = v,
            Edit::OrderPrefs(v) => to.order_tracker = Some(json!(v)),
            Edit::OffsetCache(v) => to.offset_cache = Some(v),
            Edit::Placement(edit) => {
                let placement = &mut to.placement;
                match edit {
                    PlacementEdit::Move { monitor, place } => {
                        if placement.places.len() >= MAX_PLACES
                            && !placement.places.contains_key(&monitor)
                        {
                            // Room for one: the first key that is not the
                            // monitor in use.
                            let evicted = placement
                                .places
                                .keys()
                                .find(|key| Some(*key) != placement.monitor.as_ref())
                                .cloned();
                            if let Some(key) = evicted {
                                placement.places.remove(&key);
                            }
                        }
                        placement.places.insert(monitor.clone(), place);
                        placement.monitor = Some(monitor);
                        placement.legacy = None;
                    }
                    PlacementEdit::Reset { monitor } => {
                        placement.places.remove(&monitor);
                        placement.monitor = Some(monitor);
                        placement.legacy = None;
                    }
                    PlacementEdit::Lock(locked) => placement.locked = locked,
                }
            }
            Edit::PracticePatch(patch) => {
                apply_practice_patch(&mut to.practice, &patch);
            }
            Edit::PracticePending(pending) => {
                pending.apply(&mut to.practice);
            }
        }
    }

    /// Whether `self`, made later, leaves nothing of `earlier`.
    fn replaces(&self, earlier: &Edit) -> bool {
        use PlacementEdit::{Lock, Move, Reset};
        match (self, earlier) {
            (Edit::MascotSeen(a), Edit::MascotSeen(b)) => a == b,
            (Edit::PracticePatch(_) | Edit::PracticePending(_), _)
            | (_, Edit::PracticePatch(_) | Edit::PracticePending(_)) => false,
            (Edit::Placement(a), Edit::Placement(b)) => match (a, b) {
                (Lock(_), Lock(_)) => true,
                (
                    Move { monitor: a, .. } | Reset { monitor: a },
                    Move { monitor: b, .. } | Reset { monitor: b },
                ) => a == b,
                _ => false,
            },
            _ => std::mem::discriminant(self) == std::mem::discriminant(earlier),
        }
    }

    fn field(&self) -> Option<Field> {
        match self {
            Edit::OverlayScale(_) => Some(Field::OverlayScale),
            Edit::Calibration(_) => Some(Field::Calibration),
            Edit::Look(_) => Some(Field::Look),
            Edit::Rhythm(_) => Some(Field::Rhythm),
            _ => None,
        }
    }
}

// ------------------------------------------------------------------ drafts

/// The controls with a live drag.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
enum Field {
    OverlayScale,
    Calibration,
    Look,
    Rhythm,
}

impl Field {
    /// Its key in a preview's values and in the settings.
    const fn name(self) -> &'static str {
        match self {
            Field::OverlayScale => "overlay_scale",
            Field::Calibration => "calibration_ms",
            Field::Look => "appearance",
            Field::Rhythm => "rhythm",
        }
    }
}

/// Edits in progress. They lie over the settings and are never part of them,
/// so a save for another reason cannot store one.
#[derive(Debug, Default)]
struct Drafts {
    shown: BTreeMap<Field, (String, Edit)>,
    gestures: BTreeMap<Field, VecDeque<Gesture>>,
}

#[derive(Debug)]
struct Gesture {
    id: String,
    seq: u64,
    ended: bool,
}

/// Late messages come from the last few gestures only.
const GESTURES_KEPT: usize = 16;

impl Drafts {
    /// Validate one preview without mutating any state.
    fn check_preview(&self, id: &str, seq: u64, field: Field) -> HostResult<()> {
        let Some(known) = self.gestures.get(&field) else {
            return Ok(());
        };
        if let Some(at) = known.iter().position(|g| g.id == id) {
            let newest = at + 1 == known.len();
            let gesture = &known[at];
            if !newest || gesture.ended || seq <= gesture.seq {
                return Err(ErrorCode::StaleGesture);
            }
        }
        Ok(())
    }

    /// A preview must be the newest word of the newest gesture.
    fn preview(&mut self, id: &str, seq: u64, edit: Edit) -> HostResult<()> {
        let field = edit.field().ok_or(ErrorCode::InvalidValue)?;
        self.check_preview(id, seq, field)?;
        let known = self.gestures.entry(field).or_default();
        match known.iter().position(|g| g.id == id) {
            Some(at) => {
                known[at].seq = seq;
            }
            None => {
                if known.len() == GESTURES_KEPT {
                    known.pop_front();
                }
                known.push_back(Gesture {
                    id: id.to_owned(),
                    seq,
                    ended: false,
                });
            }
        }
        self.shown.insert(field, (id.to_owned(), edit));
        Ok(())
    }

    /// The gesture's final value was sent. It ends the gestures before it too,
    /// but not one that began since.
    fn commit(&mut self, field: Field, id: &str, seq: Option<u64>) -> HostResult<()> {
        let known = self.gestures.entry(field).or_default();
        let at = match known.iter().position(|g| g.id == id) {
            Some(at) => at,
            None => {
                if known.len() == GESTURES_KEPT {
                    known.pop_front();
                }
                known.push_back(Gesture {
                    id: id.to_owned(),
                    seq: seq.unwrap_or(0),
                    ended: false,
                });
                known.len() - 1
            }
        };
        if known[at].ended || seq.is_some_and(|seq| seq < known[at].seq) {
            return Err(ErrorCode::StaleGesture);
        }
        known.iter_mut().take(at + 1).for_each(|g| g.ended = true);
        let over = |shown: &str| known.iter().any(|g| g.id == shown && g.ended);
        if self.shown.get(&field).is_some_and(|(id, _)| over(id)) {
            self.shown.remove(&field);
        }
        Ok(())
    }

    fn end_field(&mut self, field: Field) -> Option<String> {
        for gesture in self.gestures.entry(field).or_default() {
            gesture.ended = true;
        }
        self.shown.remove(&field).map(|(id, _)| id)
    }

    fn end_gesture(&mut self, id: &str, seq: u64) -> HostResult<()> {
        for known in self.gestures.values() {
            if let Some(gesture) = known.iter().find(|g| g.id == id) {
                if gesture.ended || seq <= gesture.seq {
                    return Err(ErrorCode::StaleGesture);
                }
            }
        }
        for known in self.gestures.values_mut() {
            for gesture in known.iter_mut().filter(|g| g.id == id) {
                gesture.seq = seq;
                gesture.ended = true;
            }
        }
        self.shown.retain(|_, (shown, _)| shown != id);
        Ok(())
    }

    /// The fields held now, sorted by name.
    fn fields(&self) -> Vec<String> {
        let mut names: Vec<_> = self.shown.keys().map(|f| f.name().to_owned()).collect();
        names.sort();
        names
    }

    fn over(&self, settings: &Settings) -> Settings {
        let mut settings = settings.clone();
        self.shown
            .values()
            .for_each(|(_, edit)| edit.apply(&mut settings));
        settings
    }
}

fn preview_values(edits: &[Edit]) -> PreviewValues {
    let mut values = PreviewValues::default();
    for edit in edits {
        match edit {
            Edit::OverlayScale(v) => values.overlay_scale = Some(*v),
            Edit::Calibration(v) => values.calibration_ms = Some(*v),
            Edit::Look(v) => values.appearance = Some(Appearance { overlay: v.clone() }),
            Edit::Rhythm(v) => values.rhythm = Some(migration::rhythm_to_fields(v)),
            _ => {}
        }
    }
    values
}

// ------------------------------------------------------------------- disk

/// File operations the store needs for atomic writes and recovery.
pub trait Disk: Send + Sync {
    /// The file's bytes, at most `limit` and one more.
    fn read(&self, path: &Path, limit: usize) -> io::Result<Vec<u8>>;
    /// Create `path`, which must not exist, and get the bytes onto the disk.
    /// Private until complete, then with the permissions of `like`.
    fn write_new(&self, path: &Path, bytes: &[u8], like: &Path) -> io::Result<()>;
    /// Copy into `to`, which must not exist, under the same rules.
    fn copy_new(&self, from: &Path, to: &Path) -> io::Result<()>;
    /// Put `from` in the place of the existing `to`, in one step.
    fn replace(&self, from: &Path, to: &Path) -> io::Result<()>;
    /// Give `from` the name `to`, which must not exist.
    fn publish(&self, from: &Path, to: &Path) -> io::Result<()>;
    fn remove(&self, path: &Path) -> io::Result<()>;
    fn wait(&self, time: Duration);
}

pub struct OsDisk;

impl OsDisk {
    fn create_new(
        path: &Path,
        like: &Path,
        fill: impl FnOnce(&mut fs::File) -> io::Result<()>,
    ) -> io::Result<()> {
        if let Some(parent) = path.parent() {
            let mut builder = fs::DirBuilder::new();
            builder.recursive(true);
            #[cfg(unix)]
            std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
            builder.create(parent)?;
        }
        let mut options = fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
        let mut file = options.open(path)?;
        let written = fill(&mut file)
            .and_then(|()| Self::copy_mode(&file, like))
            .and_then(|()| file.sync_all());
        drop(file);
        if written.is_err() {
            let _ = fs::remove_file(path);
        }
        written
    }

    #[cfg(unix)]
    fn copy_mode(file: &fs::File, like: &Path) -> io::Result<()> {
        use std::os::unix::fs::PermissionsExt;
        match fs::metadata(like) {
            Ok(meta) => file.set_permissions(fs::Permissions::from_mode(
                meta.permissions().mode() & 0o7777,
            )),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
            Err(error) => Err(error),
        }
    }

    /// The directory's own access list applies, and `replace` keeps the old
    /// file's.
    #[cfg(not(unix))]
    fn copy_mode(_file: &fs::File, _like: &Path) -> io::Result<()> {
        Ok(())
    }

    /// A rename is on the disk once its directory is. Some file systems
    /// cannot sync one.
    #[cfg(unix)]
    fn sync_parent(path: &Path) -> io::Result<()> {
        use io::ErrorKind::{InvalidInput, Unsupported};
        let Some(parent) = path.parent() else {
            return Ok(());
        };
        match fs::File::open(parent).and_then(|dir| dir.sync_all()) {
            Err(error) if !matches!(error.kind(), InvalidInput | Unsupported) => Err(error),
            _ => Ok(()),
        }
    }
}

impl Disk for OsDisk {
    fn read(&self, path: &Path, limit: usize) -> io::Result<Vec<u8>> {
        let mut bytes = Vec::new();
        fs::File::open(path)?
            .take(limit as u64 + 1)
            .read_to_end(&mut bytes)?;
        Ok(bytes)
    }

    fn write_new(&self, path: &Path, bytes: &[u8], like: &Path) -> io::Result<()> {
        Self::create_new(path, like, |file| file.write_all(bytes))
    }

    fn copy_new(&self, from: &Path, to: &Path) -> io::Result<()> {
        let mut source = fs::File::open(from)?;
        Self::create_new(to, from, |file| io::copy(&mut source, file).map(|_| ()))
    }

    #[cfg(unix)]
    fn replace(&self, from: &Path, to: &Path) -> io::Result<()> {
        fs::rename(from, to)?;
        Self::sync_parent(to)
    }

    #[cfg(unix)]
    fn publish(&self, from: &Path, to: &Path) -> io::Result<()> {
        match fs::hard_link(from, to) {
            Ok(()) => fs::remove_file(from)?,
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => return Err(error),
            // No hard links on this file system: the name was free a moment
            // ago, and there is only one instance.
            Err(_) => fs::rename(from, to)?,
        }
        Self::sync_parent(to)
    }

    #[cfg(windows)]
    fn replace(&self, from: &Path, to: &Path) -> io::Result<()> {
        win::replace(from, to)
    }

    #[cfg(windows)]
    fn publish(&self, from: &Path, to: &Path) -> io::Result<()> {
        win::rename(from, to, false)
    }

    fn remove(&self, path: &Path) -> io::Result<()> {
        fs::remove_file(path)
    }

    fn wait(&self, time: Duration) {
        thread::sleep(time);
    }
}

#[cfg(windows)]
mod win {
    use std::{io, os::windows::ffi::OsStrExt, path::Path, ptr};

    use windows_sys::Win32::Storage::FileSystem::{
        MoveFileExW, ReplaceFileW, MOVEFILE_REPLACE_EXISTING, MOVEFILE_WRITE_THROUGH,
        REPLACEFILE_IGNORE_MERGE_ERRORS,
    };

    fn wide(path: &Path) -> Vec<u16> {
        path.as_os_str().encode_wide().chain([0]).collect()
    }

    /// `ReplaceFileW` keeps the old file's access list. Its rarer failures can
    /// leave `to` missing, and some file systems lack it: a plain move with
    /// replacement finishes the job.
    pub fn replace(from: &Path, to: &Path) -> io::Result<()> {
        let (source, target) = (wide(from), wide(to));
        // SAFETY: both paths are NUL-terminated and outlive the call; the
        // backup name and the reserved pointers may be null.
        let done = unsafe {
            ReplaceFileW(
                target.as_ptr(),
                source.as_ptr(),
                ptr::null(),
                REPLACEFILE_IGNORE_MERGE_ERRORS,
                ptr::null(),
                ptr::null(),
            )
        };
        if done != 0 {
            return Ok(());
        }
        let error = io::Error::last_os_error();
        if super::in_use(&error) {
            return Err(error);
        }
        rename(from, to, true)
    }

    pub fn rename(from: &Path, to: &Path, replace: bool) -> io::Result<()> {
        let (source, target) = (wide(from), wide(to));
        let flags = if replace {
            MOVEFILE_WRITE_THROUGH | MOVEFILE_REPLACE_EXISTING
        } else {
            MOVEFILE_WRITE_THROUGH
        };
        // SAFETY: both paths are NUL-terminated and outlive the call.
        if unsafe { MoveFileExW(source.as_ptr(), target.as_ptr(), flags) } != 0 {
            Ok(())
        } else {
            Err(io::Error::last_os_error())
        }
    }
}

/// Another program has the file open (a virus scanner, a backup): it passes.
fn in_use(error: &io::Error) -> bool {
    use io::ErrorKind::{Interrupted, ResourceBusy, TimedOut, WouldBlock};
    matches!(
        error.kind(),
        Interrupted | ResourceBusy | TimedOut | WouldBlock
    ) || (cfg!(windows)
        // Access denied, sharing violation, lock violation.
        && matches!(error.raw_os_error(), Some(5 | 32 | 33)))
}

const RETRY_WAITS_MS: [u64; 3] = [50, 100, 150];

// ------------------------------------------------------------------- files

enum Content {
    Absent,
    Good(Vec<u8>, Map<String, Value>),
    Damaged(Vec<u8>, Damage),
}

/// The settings file with its siblings: `.bak`, the last good copy, and
/// `.bad`, whatever could not be read as settings.
struct Files {
    path: PathBuf,
    backup: PathBuf,
    disk: Box<dyn Disk>,
}

fn sibling(path: &Path, suffix: &str) -> PathBuf {
    let mut name = path.as_os_str().to_owned();
    name.push(suffix);
    name.into()
}

impl Files {
    fn retry<T>(
        &self,
        waits: &[u64],
        again: impl Fn(&io::Error) -> bool,
        mut run: impl FnMut() -> io::Result<T>,
    ) -> io::Result<T> {
        for wait in waits {
            match run() {
                Err(error) if again(&error) => self.disk.wait(Duration::from_millis(*wait)),
                result => return result,
            }
        }
        run()
    }

    fn read(&self, path: &Path, waits: &[u64]) -> io::Result<Content> {
        let bytes = self.retry(
            waits,
            |error| error.kind() != io::ErrorKind::NotFound,
            || self.disk.read(path, MAX_FILE_BYTES),
        );
        match bytes {
            Ok(bytes) => Ok(match migration::parse(&bytes) {
                Ok(map) => Content::Good(bytes, map),
                Err(damage) => Content::Damaged(bytes, damage),
            }),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(Content::Absent),
            Err(error) => Err(error),
        }
    }

    /// Keep a damaged file under a name of its own. A copy kept before, by an
    /// earlier launch, is enough.
    fn preserve(&self, path: &Path, bytes: &[u8], damage: Damage) -> io::Result<()> {
        // FNV-1a: the same bytes give the same name.
        let hash = bytes.iter().fold(0xcbf2_9ce4_8422_2325_u64, |hash, b| {
            (hash ^ u64::from(*b)).wrapping_mul(0x0100_0000_01b3)
        });
        let names = [
            ".bad".to_owned(),
            format!(".bad.{hash:016x}"),
            format!(".bad.{}", nonce()),
        ];
        for name in names {
            let kept = sibling(&self.path, &name);
            // `bytes` is only the start of a file that is too large.
            let written = if damage == Damage::TooLarge {
                self.disk.copy_new(path, &kept)
            } else {
                self.disk.write_new(&kept, bytes, path)
            };
            match written {
                Ok(()) => {
                    return if self.disk.read(&kept, MAX_FILE_BYTES)? == bytes {
                        Ok(())
                    } else {
                        Err(io::ErrorKind::InvalidData.into())
                    };
                }
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {
                    if self.disk.read(&kept, MAX_FILE_BYTES)? == bytes {
                        return Ok(());
                    }
                }
                Err(error) => return Err(error),
            }
        }
        Err(io::ErrorKind::AlreadyExists.into())
    }

    /// Write `bytes` beside `target`, check them, and put them in its place.
    fn put(&self, target: &Path, bytes: &[u8], exists: bool) -> io::Result<()> {
        let temp = sibling(target, &format!(".tmp.{}", nonce()));
        let result = self
            .disk
            .write_new(&temp, bytes, &self.path)
            .and_then(|()| {
                if self.disk.read(&temp, MAX_FILE_BYTES)? != bytes {
                    return Err(io::ErrorKind::InvalidData.into());
                }
                self.retry(&RETRY_WAITS_MS, in_use, || {
                    if exists {
                        self.disk.replace(&temp, target)
                    } else {
                        self.disk.publish(&temp, target)
                    }
                })
            });
        if result.is_err() {
            let _ = self.disk.remove(&temp);
        }
        result
    }

    /// `good` was just read from the settings file and parsed.
    fn back_up(&self, good: &[u8]) -> io::Result<()> {
        let exists = match self.disk.read(&self.backup, MAX_FILE_BYTES) {
            Ok(old) if old == good => return Ok(()),
            Err(error) if error.kind() == io::ErrorKind::NotFound => false,
            Ok(_) => true,
            Err(error) => return Err(error),
        };
        self.put(&self.backup, good, exists)
    }

    /// Store the settings. The file is replaced whole or not at all, and what
    /// it held before stays: good as `.bak`, damaged as `.bad`.
    fn save(&self, settings: &Settings) -> io::Result<()> {
        let bytes = migration::write(&settings.document()).into_bytes();
        // What cannot be read back is not worth a good file.
        if migration::parse(&bytes).is_err() {
            return Err(io::ErrorKind::InvalidData.into());
        }
        let exists = match self.read(&self.path, &RETRY_WAITS_MS)? {
            Content::Good(old, _) if old == bytes => return Ok(()),
            Content::Good(old, _) => {
                self.back_up(&old)?;
                true
            }
            Content::Damaged(old, damage) => {
                self.preserve(&self.path, &old, damage)?;
                true
            }
            Content::Absent => false,
        };
        self.put(&self.path, &bytes, exists)
    }
}

fn nonce() -> String {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_nanos());
    let next = NEXT.fetch_add(1, Ordering::Relaxed);
    format!("{}.{now:x}.{next}", std::process::id())
}

// ------------------------------------------------------------------- store

/// Where this session's settings came from.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Origin {
    FirstRun,
    File,
    /// The file was missing or damaged, its last good copy was not.
    Backup,
    /// The file was damaged and there was no good copy.
    Defaults,
    /// The file is there and cannot be read now. Shown: its last good copy or
    /// the defaults.
    Blocked,
}

struct Loaded {
    settings: Settings,
    origin: Origin,
    /// The file must be written now, before anything is edited.
    repair: bool,
}

struct Model {
    settings: Settings,
    drafts: Drafts,
    revision: u64,
    origin: Origin,
    /// The user's edits of a blocked session, oldest first.
    pending: Vec<Edit>,
    /// The last write failed: the file is behind.
    behind: bool,
    /// Tracker prefs were accepted and no write has taken them up yet.
    /// Whoever set this is on the way to write them.
    accepted: bool,
    /// The file was read again and nobody has been told yet.
    recovered: bool,
    persistence: SettingsPersistence,
    /// Contiguous Practice client patch sequence watermarks scoped per page
    /// load (`client_id`), wire-only and never stored to disk.
    practice_acked_client: Option<String>,
    practice_acked_seq: u64,
    practice_clients: std::collections::BTreeMap<String, (u64, BTreeSet<u64>)>,
}

impl Model {
    fn capture(&mut self, settings: &Settings) -> SettingsSnapshot {
        self.revision += 1;
        SettingsSnapshot {
            active_draft_fields: self.drafts.fields(),
            ..settings.snapshot(self.revision)
        }
    }

    fn committed(&mut self) -> SettingsSnapshot {
        let settings = self.settings.clone();
        self.capture(&settings)
    }

    fn note_practice_seq(&mut self, client_id: Option<&str>, seq: Option<u64>) {
        let (Some(client), Some(seq)) = (client_id, seq) else {
            return;
        };
        if client.is_empty() || client.len() > MAX_ROUND_ID {
            return;
        }
        if !self.practice_clients.contains_key(client) && self.practice_clients.len() >= 8 {
            if let Some(oldest) = self.practice_clients.keys().next().cloned() {
                self.practice_clients.remove(&oldest);
            }
        }
        let (watermark, seen) = self
            .practice_clients
            .entry(client.to_owned())
            .or_insert_with(|| (0, BTreeSet::new()));
        if seq > *watermark {
            seen.insert(seq);
            while seen.remove(&(*watermark + 1)) {
                *watermark += 1;
            }
        }
        self.practice_acked_client = Some(client.to_owned());
        self.practice_acked_seq = *watermark;
    }

    fn practice_wire(&self, revision: u64) -> PracticeRecords {
        let ack = self
            .practice_acked_client
            .as_ref()
            .filter(|_| self.practice_acked_seq > 0);
        PracticeRecords {
            revision: Some(revision),
            acked_client: ack.cloned(),
            acked_seq: ack.map(|_| self.practice_acked_seq),
            ..self.settings.practice.clone()
        }
    }

    fn blocked(&self) -> bool {
        self.origin == Origin::Blocked
    }

    /// Remember an edit of a blocked session for when the file reads again.
    /// Practice patches compact into one bounded [`PendingPractice`] entry.
    fn hold(&mut self, edit: Edit) {
        if let Edit::PracticePatch(patch) = edit {
            if let Some(Edit::PracticePending(acc)) = self
                .pending
                .iter_mut()
                .find(|e| matches!(e, Edit::PracticePending(_)))
            {
                acc.fold(&patch);
            } else {
                let mut acc = PendingPractice::default();
                acc.fold(&patch);
                self.pending.push(Edit::PracticePending(acc));
            }
            return;
        }
        self.pending.retain(|earlier| !edit.replaces(earlier));
        self.pending.push(edit);
    }

    /// Number a change of what is on the disk. Called under the same hold as
    /// the change, so no transition is missed.
    fn note_persistence(&mut self) {
        let blocked = self.blocked();
        let unsaved = blocked || self.behind;
        if (self.persistence.unsaved, self.persistence.blocked) != (unsaved, blocked) {
            self.persistence = SettingsPersistence {
                revision: self.persistence.revision + 1,
                unsaved,
                blocked,
            };
        }
    }
}

/// What a commit did.
#[derive(Clone, Debug, PartialEq)]
pub struct Committed {
    pub before: Settings,
    pub after: Settings,
    pub snapshot: SettingsSnapshot,
    /// On the disk. If not, the session has it and a later write brings it.
    pub saved: bool,
}

#[derive(Default)]
struct FlushGate {
    dirty: bool,
    stopped: bool,
}

/// The FIFO queue lets `Store::close` stop new writers and drain accepted
/// edits in arrival order before the final flush.
#[derive(Default)]
struct Admission {
    closed: bool,
    in_flight: usize,
    next_ticket: u64,
    serving: u64,
}

struct WriterTicket<'a> {
    gate: &'a (Mutex<Admission>, Condvar),
}

impl Drop for WriterTicket<'_> {
    fn drop(&mut self) {
        let (mutex, cv) = self.gate;
        let mut state = lock(mutex);
        state.serving += 1;
        state.in_flight -= 1;
        cv.notify_all();
    }
}

struct MemoryAdmit<'a> {
    gate: &'a (Mutex<Admission>, Condvar),
}

impl Drop for MemoryAdmit<'_> {
    fn drop(&mut self) {
        let (mutex, cv) = self.gate;
        let mut state = lock(mutex);
        state.in_flight -= 1;
        if state.in_flight == 0 {
            cv.notify_all();
        }
    }
}

pub struct Store {
    files: Files,
    seed: Seed,
    /// Held over a whole read-modify-write, so saves reach the disk in the
    /// order they were made. Taken before `model`.
    writer: Mutex<()>,
    /// Never held while the disk works: a reader does not wait for a save.
    model: Mutex<Model>,
    /// Serializes writer admission in arrival order and lets [`Store::close`]
    /// stop new admission while draining everything already admitted.
    admission: (Mutex<Admission>, Condvar),
    /// Wakes the dedicated background order-prefs flush worker and stops it
    /// cleanly inside [`Store::close`] and on drop.
    flush_wake: Arc<(Mutex<FlushGate>, Condvar)>,
    flush_worker: Mutex<Option<thread::JoinHandle<()>>>,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

impl Store {
    pub fn open(path: PathBuf, disk: Box<dyn Disk>, seed: Seed) -> Self {
        let files = Files {
            backup: sibling(&path, ".bak"),
            path,
            disk,
        };
        let loaded = Self::load(&files, &seed, &RETRY_WAITS_MS);
        let behind = loaded.repair && files.save(&loaded.settings).is_err();
        let blocked = loaded.origin == Origin::Blocked;
        Store {
            files,
            seed,
            writer: Mutex::new(()),
            model: Mutex::new(Model {
                settings: loaded.settings,
                drafts: Drafts::default(),
                revision: 0,
                origin: loaded.origin,
                pending: Vec::new(),
                behind,
                accepted: false,
                recovered: false,
                persistence: SettingsPersistence {
                    revision: 1,
                    unsaved: blocked || behind,
                    blocked,
                },
                practice_acked_client: None,
                practice_acked_seq: 0,
                practice_clients: std::collections::BTreeMap::new(),
            }),
            admission: (Mutex::new(Admission::default()), Condvar::new()),
            flush_wake: Arc::new((Mutex::new(FlushGate::default()), Condvar::new())),
            flush_worker: Mutex::new(None),
        }
    }

    /// Number of queued edits held while the settings file is blocked.
    pub fn pending_len(&self) -> usize {
        lock(&self.model).pending.len()
    }

    /// Number of writers currently admitted or waiting in the FIFO queue.
    pub fn in_flight_writers(&self) -> usize {
        lock(&self.admission.0).in_flight
    }

    /// Number of rounds held in the compacted blocked Practice entry.
    pub fn pending_practice_rounds(&self) -> usize {
        lock(&self.model)
            .pending
            .iter()
            .find_map(|edit| match edit {
                Edit::PracticePending(acc) => Some(acc.round_count()),
                _ => None,
            })
            .unwrap_or(0)
    }

    fn admit_writer(&self) -> HostResult<WriterTicket<'_>> {
        let (mutex, cv) = &self.admission;
        let mut state = lock(mutex);
        if state.closed {
            return Err(ErrorCode::NotReady);
        }
        let ticket = state.next_ticket;
        state.next_ticket += 1;
        state.in_flight += 1;
        while state.serving != ticket {
            state = cv.wait(state).unwrap_or_else(PoisonError::into_inner);
        }
        Ok(WriterTicket {
            gate: &self.admission,
        })
    }

    fn admit_memory(&self) -> HostResult<MemoryAdmit<'_>> {
        let (mutex, _) = &self.admission;
        let mut state = lock(mutex);
        if state.closed {
            return Err(ErrorCode::NotReady);
        }
        state.in_flight += 1;
        Ok(MemoryAdmit {
            gate: &self.admission,
        })
    }

    fn load(files: &Files, seed: &Seed, waits: &[u64]) -> Loaded {
        let main = files.read(&files.path, waits);
        if let Ok(Content::Good(_, map)) = main {
            return Loaded {
                settings: migration::read(map, seed),
                origin: Origin::File,
                repair: false,
            };
        }
        let backup = files.read(&files.backup, waits);
        // Keep the evidence before anything may replace it.
        let kept = |path: &Path, content: &io::Result<Content>| match content {
            Ok(Content::Damaged(bytes, damage)) => files.preserve(path, bytes, *damage).is_ok(),
            Ok(_) => true,
            Err(_) => false,
        };
        let safe = kept(&files.path, &main) && kept(&files.backup, &backup);
        let first_run = matches!((&main, &backup), (Ok(Content::Absent), Ok(Content::Absent)));
        let (settings, origin) = match backup {
            Ok(Content::Good(_, map)) => (migration::read(map, seed), Origin::Backup),
            _ if first_run => (Settings::first_run(seed), Origin::FirstRun),
            _ => (Settings::reset(seed), Origin::Defaults),
        };
        Loaded {
            settings,
            origin: if safe { origin } else { Origin::Blocked },
            // At once, or every launch would find the damage again.
            repair: safe && origin != Origin::FirstRun,
        }
    }

    pub fn origin(&self) -> Origin {
        lock(&self.model).origin
    }

    /// Whether this session's edits are not reaching the disk.
    pub fn unsaved(&self) -> bool {
        self.persistence().unsaved
    }

    pub fn persistence(&self) -> SettingsPersistence {
        lock(&self.model).persistence
    }

    /// The stored settings with their snapshot, as of one moment.
    fn current(&self) -> (Settings, SettingsSnapshot) {
        let mut model = lock(&self.model);
        (model.settings.clone(), model.committed())
    }

    /// True once after the settings file of a blocked session was read, by
    /// whichever call found it readable.
    fn take_recovered(&self) -> bool {
        std::mem::take(&mut lock(&self.model).recovered)
    }

    /// The stored settings, without drafts.
    pub fn settings(&self) -> Settings {
        lock(&self.model).settings.clone()
    }

    pub fn snapshot(&self) -> SettingsSnapshot {
        lock(&self.model).committed()
    }

    /// What the live surfaces show: drafts included.
    pub fn live(&self) -> Settings {
        let model = lock(&self.model);
        model.drafts.over(&model.settings)
    }

    pub fn commit(&self, patch: Patch, commit: Commit) -> HostResult<Committed> {
        let edits = check(patch)?;
        let gesture = match commit {
            Commit::Store => None,
            Commit::Gesture { gesture, seq } => gesture.map(|id| (id, seq)),
            Commit::Preview { .. } => return Err(ErrorCode::InvalidValue),
        };
        self.store(edits, gesture)
    }

    pub fn commit_placement(&self, edit: PlacementEdit) -> HostResult<Committed> {
        self.store(vec![check_placement(edit)?], None)
    }

    pub fn commit_practice_patch(&self, patch: PracticePatch) -> HostResult<(Committed, usize)> {
        self.commit_practice_patch_seq(patch, None, None)
    }

    pub fn commit_practice_patch_seq(
        &self,
        patch: PracticePatch,
        client_id: Option<String>,
        seq: Option<u64>,
    ) -> HostResult<(Committed, usize)> {
        let checked = check_practice_patch(patch)?;
        self.store_inner(
            vec![Edit::PracticePatch(checked)],
            None,
            Some((client_id, seq)),
        )
    }

    /// Practice's records, or `NotReady` while the file that holds them
    /// cannot be read: what is shown instead must not pass for the user's.
    pub fn practice(&self) -> HostResult<PracticeRecords> {
        if lock(&self.model).blocked() {
            self.reread(&lock(&self.writer), &[]);
        }
        let model = lock(&self.model);
        if model.blocked() {
            return Err(ErrorCode::NotReady);
        }
        Ok(model.practice_wire(model.revision))
    }

    /// Current practice records and snapshot revision under one model lock.
    fn current_practice(&self) -> (Settings, SettingsSnapshot, PracticeRecords) {
        let mut model = lock(&self.model);
        let settings = model.settings.clone();
        let snapshot = model.committed();
        let practice = model.practice_wire(snapshot.revision);
        (settings, snapshot, practice)
    }

    /// Refused while the session is blocked: the next round brings a newer
    /// cache, and the user did not ask for this one.
    pub fn commit_offset_cache(&self, cache: WarmCache) -> HostResult<Committed> {
        let finite = [cache.offset_ms, cache.uncertainty_ms, cache.drift_ppm]
            .iter()
            .all(|v| v.is_finite());
        if !finite {
            return Err(ErrorCode::InvalidValue);
        }
        self.store(vec![Edit::OffsetCache(migration::round_cache(cache))], None)
    }

    fn store(
        &self,
        edits: Vec<Edit>,
        gesture: Option<(String, Option<u64>)>,
    ) -> HostResult<Committed> {
        self.store_inner(edits, gesture, None)
            .map(|(committed, _)| committed)
    }

    fn store_inner(
        &self,
        edits: Vec<Edit>,
        gesture: Option<(String, Option<u64>)>,
        practice_seq: Option<(Option<String>, Option<u64>)>,
    ) -> HostResult<(Committed, usize)> {
        let _ticket = self.admit_writer()?;
        let writer = lock(&self.writer);
        let before = self.settings();
        self.reread(&writer, &[]);
        let mut model = lock(&self.model);
        let automatic = edits.iter().any(|e| matches!(e, Edit::OffsetCache(_)));
        if model.blocked() && automatic {
            return Err(ErrorCode::SettingsUnsaved);
        }
        for field in edits.iter().filter_map(Edit::field) {
            match &gesture {
                Some((id, seq)) => model.drafts.commit(field, id, *seq)?,
                None => {
                    model.drafts.end_field(field);
                }
            }
        }
        let current = model.settings.clone();
        let mut added_rounds = 0;
        for edit in &edits {
            if let Edit::PracticePatch(patch) = edit {
                added_rounds += apply_practice_patch(&mut model.settings.practice, patch);
            } else {
                edit.apply(&mut model.settings);
            }
        }
        if let Some((client_id, seq)) = practice_seq {
            model.note_practice_seq(client_id.as_deref(), seq);
        }
        let after = model.settings.clone();
        let snapshot = model.committed();
        let mut saved = !model.blocked();
        if model.blocked() {
            edits.into_iter().for_each(|edit| model.hold(edit));
        } else if after != current || model.behind || model.accepted {
            model.accepted = false;
            drop(model);
            saved = self.write(&writer, &after);
        }
        Ok((
            Committed {
                before,
                after,
                snapshot,
                saved,
            },
            added_rounds,
        ))
    }

    /// Take the tracker's prefs in memory only, so also while the disk is
    /// still busy with a prior save: from here on every write has them, the
    /// one at exit too. True if no flush was already owed for accepted prefs;
    /// otherwise there is nothing to write or a flush is already queued.
    pub fn accept_order_prefs(&self, prefs: OrderPrefs) -> HostResult<bool> {
        let edits = check(Patch::OrderPrefs(prefs))?;
        let _admitted = self.admit_memory()?;
        let mut model = lock(&self.model);
        let before = model.settings.order_tracker.clone();
        edits.iter().for_each(|e| e.apply(&mut model.settings));
        if model.blocked() {
            edits.into_iter().for_each(|edit| model.hold(edit));
        } else if model.settings.order_tracker == before && !model.behind {
            return Ok(false);
        }
        Ok(!std::mem::replace(&mut model.accepted, true))
    }

    fn has_accepted(&self) -> bool {
        lock(&self.model).accepted
    }

    /// Write what was accepted, unless another write took it along; true if
    /// the disk has it.
    pub fn write_accepted(&self) -> bool {
        self.flush_after(&[]).0
    }

    fn write(&self, _writer: &MutexGuard<'_, ()>, settings: &Settings) -> bool {
        let saved = self.files.save(settings);
        if let Err(error) = &saved {
            // The kind only: a path would name the user.
            eprintln!("settings not saved: {}", error.kind());
        }
        let mut model = lock(&self.model);
        model.behind = saved.is_err();
        model.note_persistence();
        saved.is_ok()
    }

    /// If the session is blocked, look at the file again. Once it reads, the
    /// user's edits go on top of it, it is backed up, and writing is allowed.
    fn reread(&self, writer: &MutexGuard<'_, ()>, waits: &[u64]) {
        if !lock(&self.model).blocked() {
            return;
        }
        let loaded = Self::load(&self.files, &self.seed, waits);
        if loaded.origin == Origin::Blocked {
            return;
        }
        if loaded.origin == Origin::File {
            let backed_up = match self.files.read(&self.files.path, &[]) {
                Ok(Content::Good(bytes, _)) => self.files.back_up(&bytes),
                _ => return,
            };
            if backed_up.is_err() {
                return;
            }
        }
        let mut model = lock(&self.model);
        model.origin = loaded.origin;
        model.recovered = true;
        model.settings = loaded.settings;
        let pending = std::mem::take(&mut model.pending);
        pending.iter().for_each(|e| e.apply(&mut model.settings));
        if loaded.repair || !pending.is_empty() {
            model.accepted = false;
            let settings = model.settings.clone();
            drop(model);
            self.write(writer, &settings);
        } else {
            model.note_persistence();
        }
    }

    /// Try again to get this session's edits onto the disk; true once nothing
    /// is left to write.
    pub fn flush(&self) -> bool {
        self.flush_after(&RETRY_WAITS_MS).0
    }

    /// Returns `(clean, changed)`: `clean` is true once nothing is left to
    /// write; `changed` is true when accepted or behind edits were processed.
    fn flush_after(&self, waits: &[u64]) -> (bool, bool) {
        let writer = lock(&self.writer);
        self.reread(&writer, waits);
        let mut model = lock(&self.model);
        let accepted = std::mem::take(&mut model.accepted);
        if model.blocked() || !(model.behind || accepted) {
            return (!model.blocked(), accepted);
        }
        let settings = model.settings.clone();
        drop(model);
        (self.write(&writer, &settings), true)
    }

    fn stop_flush_worker(&self) {
        {
            let (gate, cv) = &*self.flush_wake;
            let mut state = lock(gate);
            state.stopped = true;
            cv.notify_all();
        }
        let handle = lock(&self.flush_worker).take();
        if let Some(handle) = handle {
            if handle.thread().id() != thread::current().id() {
                let _ = handle.join();
            }
        }
    }

    /// Stop admitting new edits, wait for every edit already admitted (in
    /// arrival order) plus any background order-prefs flush, then write what
    /// is left and report whether the file has it all.
    pub fn close(&self) -> bool {
        {
            let (mutex, cv) = &self.admission;
            let mut state = lock(mutex);
            state.closed = true;
            while state.in_flight > 0 {
                state = cv.wait(state).unwrap_or_else(PoisonError::into_inner);
            }
        }
        self.stop_flush_worker();
        self.flush()
    }

    fn closed(&self) -> bool {
        lock(&self.admission.0).closed
    }

    /// Show an edit in progress. Returns what the page that sent it is told
    /// (the settings with it) and what the live surfaces get.
    pub fn preview(
        &self,
        patch: Patch,
        gesture: Option<String>,
        seq: Option<u64>,
    ) -> HostResult<(SettingsSnapshot, SettingsPreview)> {
        let edits = check(patch)?;
        let mut model = lock(&self.model);
        // A caller without gestures still sends its previews in order.
        let gesture = gesture.unwrap_or_else(|| format!("host-{}", model.revision));
        let seq = seq.unwrap_or(model.revision);
        for edit in &edits {
            let field = edit.field().ok_or(ErrorCode::InvalidValue)?;
            model.drafts.check_preview(&gesture, seq, field)?;
        }
        for edit in &edits {
            model.drafts.preview(&gesture, seq, edit.clone())?;
        }
        let live = model.drafts.over(&model.settings);
        let values = preview_values(&edits);
        let snapshot = model.capture(&live);
        let preview = SettingsPreview {
            gesture,
            seq,
            values,
            settings_revision: snapshot.revision,
        };
        Ok((snapshot, preview))
    }

    /// The same for several fields at once; without any the gesture is over.
    pub fn preview_values(&self, preview: SettingsPreview) -> HostResult<SettingsPreview> {
        let SettingsPreview {
            gesture,
            seq,
            values,
            ..
        } = preview;
        let patches = [
            values.overlay_scale.map(|v| Patch::OverlayScale(v.into())),
            values.calibration_ms.map(|v| Patch::Calibration(v.into())),
            values.appearance.map(|v| Patch::Appearance(v.overlay)),
            values.rhythm.map(Patch::Rhythm),
        ];
        let mut edits = Vec::new();
        for patch in patches.into_iter().flatten() {
            edits.extend(check(patch)?);
        }
        let mut model = lock(&self.model);
        if edits.is_empty() {
            model.drafts.end_gesture(&gesture, seq)?;
        } else {
            // Validate every field before mutating any of them.
            for edit in &edits {
                let field = edit.field().ok_or(ErrorCode::InvalidValue)?;
                model.drafts.check_preview(&gesture, seq, field)?;
            }
            for edit in &edits {
                model.drafts.preview(&gesture, seq, edit.clone())?;
            }
        }
        Ok(SettingsPreview {
            gesture,
            seq,
            values: preview_values(&edits),
            settings_revision: model.revision,
        })
    }

    /// Drop the draft of one field; the preview that ends it, if there was one.
    pub fn clear_preview(&self, field: PreviewField) -> Option<SettingsPreview> {
        let field = match field {
            PreviewField::OverlayScale => Field::OverlayScale,
            PreviewField::CalibrationMs => Field::Calibration,
        };
        let mut model = lock(&self.model);
        let gesture = model.drafts.end_field(field)?;
        Some(ended(gesture, model.revision))
    }

    /// Drop every draft: the page that held them is gone.
    pub fn clear_previews(&self) -> Vec<SettingsPreview> {
        let mut model = lock(&self.model);
        let held: Vec<Field> = model.drafts.shown.keys().copied().collect();
        let mut gestures: Vec<String> = held
            .into_iter()
            .filter_map(|field| model.drafts.end_field(field))
            .collect();
        // One gesture may hold several fields.
        gestures.sort();
        gestures.dedup();
        gestures
            .into_iter()
            .map(|gesture| ended(gesture, model.revision))
            .collect()
    }
}

impl Drop for Store {
    fn drop(&mut self) {
        self.stop_flush_worker();
    }
}

/// The preview that ends a gesture from this side.
fn ended(gesture: String, settings_revision: u64) -> SettingsPreview {
    SettingsPreview {
        gesture,
        // After every one the gesture sent: the largest a page holds.
        seq: u64::MAX >> 11,
        values: PreviewValues::default(),
        settings_revision,
    }
}

// --------------------------------------------------------------- the port

type Listener = Box<dyn Fn(&Settings, &Settings, &SettingsSnapshot) + Send + Sync>;

/// How often a session that cannot save looks again.
const LOOK_AGAIN: Duration = Duration::from_secs(5);

/// What the pages and the listeners were last told.
struct Told {
    settings: Settings,
    persistence: u64,
    listeners: Vec<Listener>,
}

/// The store and everyone who hears of its changes.
pub struct Host {
    store: Store,
    /// The settings the other modules started from.
    opened: Settings,
    push: Box<dyn Fn(Push) + Send + Sync>,
    /// Held over a capture and its delivery, so pages and listeners get every
    /// change once and in order, whichever writer made it. Taken before the
    /// store's locks. A listener must not write settings.
    told: Mutex<Told>,
    /// The thread that looks again is running.
    waiting: AtomicBool,
}

impl Host {
    pub fn new(store: Store, push: impl Fn(Push) + Send + Sync + 'static) -> Self {
        let opened = store.settings();
        let told = Told {
            settings: opened.clone(),
            persistence: store.persistence().revision,
            listeners: Vec::new(),
        };
        Host {
            store,
            opened,
            push: Box::new(push),
            told: Mutex::new(told),
            waiting: AtomicBool::new(false),
        }
    }

    pub fn store(&self) -> &Store {
        &self.store
    }

    pub fn on_change(
        &self,
        listen: impl Fn(&Settings, &Settings, &SettingsSnapshot) + Send + Sync + 'static,
    ) {
        let mut told = lock(&self.told);
        // What changed while the modules started had no listener yet.
        if told.settings != self.opened {
            let (now, snapshot) = self.store.current();
            listen(&self.opened, &now, &snapshot);
        }
        told.listeners.push(Box::new(listen));
    }

    /// Tell everyone what the settings are now.
    fn announce(&self) {
        let mut told = lock(&self.told);
        let (now, snapshot, practice) = self.store.current_practice();
        (self.push)(Push::SettingsChanged(snapshot.clone()));
        let practice_changed = told.settings.practice != now.practice;
        let before = std::mem::replace(&mut told.settings, now);
        if practice_changed && !self.store.persistence().blocked {
            (self.push)(Push::PracticeRecordsChanged(practice));
        }
        for listen in &told.listeners {
            listen(&before, &told.settings, &snapshot);
        }
    }

    fn tell_persistence(&self) {
        let mut told = lock(&self.told);
        let now = self.store.persistence();
        if now.revision > told.persistence {
            told.persistence = now.revision;
            (self.push)(Push::SettingsPersistence(now));
        }
    }

    /// After every write, also a refused one: it may have been the one that
    /// found the file readable again.
    fn settle(self: &Arc<Self>, changed: bool) {
        let recovered = self.store.take_recovered();
        if changed || recovered {
            self.announce();
        }
        self.tell_persistence();
        self.keep_trying();
    }

    /// An edit that no window's snapshot shows.
    fn quietly(self: &Arc<Self>, done: HostResult<Committed>) -> HostResult<()> {
        self.settle(false);
        stored_or_told(&done?)
    }

    pub fn apply(self: &Arc<Self>, patch: Patch, commit: Commit) -> HostResult<SettingsSnapshot> {
        if let Commit::Preview { gesture, seq } = commit {
            let _told = lock(&self.told);
            let (snapshot, preview) = self.store.preview(patch, gesture, seq)?;
            (self.push)(Push::SettingsPreview(preview));
            return Ok(snapshot);
        }
        let done = self.store.commit(patch, commit);
        self.settle(done.is_ok());
        let done = done?;
        stored_or_told(&done).map(|()| done.snapshot)
    }

    /// Schedule the dedicated background flush worker to write tracker prefs
    /// accepted by [`Store::accept_order_prefs`], returning immediately without
    /// waiting for the disk so command workers never block on disk I/O. Any
    /// write failure or recovery reaches Setup as a persistence change.
    pub fn save_accepted(self: &Arc<Self>, mine: bool) -> HostResult<()> {
        if mine || self.store.has_accepted() {
            self.wake_order_flusher();
        }
        (!self.store.unsaved())
            .then_some(())
            .ok_or(ErrorCode::SettingsUnsaved)
    }

    fn wake_order_flusher(self: &Arc<Self>) {
        {
            let (gate, cv) = &*self.store.flush_wake;
            let mut state = lock(gate);
            if state.stopped {
                return;
            }
            state.dirty = true;
            cv.notify_one();
        }
        let mut slot = lock(&self.store.flush_worker);
        if slot.is_some() || self.store.closed() {
            return;
        }
        let wake = Arc::clone(&self.store.flush_wake);
        let weak = Arc::downgrade(self);
        match thread::Builder::new()
            .name("settings-order-flush".to_owned())
            .spawn(move || order_flush_loop(wake, weak))
        {
            Ok(handle) => *slot = Some(handle),
            Err(error) => eprintln!("settings flush worker: {error}"),
        }
    }

    pub fn preview(&self, preview: SettingsPreview) -> HostResult<()> {
        let _told = lock(&self.told);
        let preview = self.store.preview_values(preview)?;
        (self.push)(Push::SettingsPreview(preview));
        Ok(())
    }

    pub fn clear_preview(&self, field: PreviewField) {
        let _told = lock(&self.told);
        if let Some(preview) = self.store.clear_preview(field) {
            (self.push)(Push::SettingsPreview(preview));
        }
    }

    pub fn clear_previews(&self) {
        let _told = lock(&self.told);
        for preview in self.store.clear_previews() {
            (self.push)(Push::SettingsPreview(preview));
        }
    }

    pub fn practice_records(self: &Arc<Self>) -> HostResult<PracticeRecords> {
        let records = self.store.practice();
        self.settle(false);
        records
    }

    pub fn patch_practice_records(
        self: &Arc<Self>,
        patch: PracticePatch,
    ) -> HostResult<PracticePatchAck> {
        self.patch_practice_records_seq(patch, None, None)
    }

    pub fn patch_practice_records_seq(
        self: &Arc<Self>,
        patch: PracticePatch,
        client_id: Option<String>,
        seq: Option<u64>,
    ) -> HostResult<PracticePatchAck> {
        let done = self.store.commit_practice_patch_seq(patch, client_id, seq);
        self.settle(false);
        let (committed, added_rounds) = done?;
        if self.store.persistence().blocked {
            return Err(ErrorCode::SettingsUnsaved);
        }
        let records = {
            let mut told = lock(&self.told);
            let (now, _snapshot, records) = self.store.current_practice();
            told.settings.practice = now.practice;
            (self.push)(Push::PracticeRecordsChanged(records.clone()));
            records
        };
        stored_or_told(&committed).map(|()| PracticePatchAck {
            records,
            added_rounds,
        })
    }

    pub fn save_offset_cache(self: &Arc<Self>, cache: WarmCache) -> HostResult<()> {
        self.quietly(self.store.commit_offset_cache(cache))
    }

    pub fn save_placement(self: &Arc<Self>, edit: PlacementEdit) -> HostResult<()> {
        self.quietly(self.store.commit_placement(edit))
    }

    /// One more try to save; true once nothing is left to write.
    pub fn look_again(&self) -> bool {
        let clean = self.store.flush();
        if self.store.take_recovered() {
            self.announce();
        }
        self.tell_persistence();
        clean
    }

    /// While a save is outstanding, one thread looks again now and then.
    fn keep_trying(self: &Arc<Self>) {
        if self.store.closed() || !self.store.unsaved() || self.waiting.swap(true, Ordering::AcqRel)
        {
            return;
        }
        let host = Arc::clone(self);
        thread::spawn(move || loop {
            thread::sleep(LOOK_AGAIN);
            if host.store.closed() || host.look_again() {
                host.waiting.store(false, Ordering::Release);
                // A save that failed since then found this thread running.
                host.keep_trying();
                return;
            }
        });
    }
}

fn order_flush_loop(wake: Arc<(Mutex<FlushGate>, Condvar)>, weak: Weak<Host>) {
    loop {
        {
            let (gate, cv) = &*wake;
            let mut state = lock(gate);
            while !state.dirty && !state.stopped {
                state = cv.wait(state).unwrap_or_else(PoisonError::into_inner);
            }
            if state.stopped {
                return;
            }
            state.dirty = false;
        }
        let Some(host) = weak.upgrade() else {
            return;
        };
        let (_, changed) = host.store.flush_after(&[]);
        host.settle(changed);
        drop(host);
    }
}

fn stored_or_told(done: &Committed) -> HostResult<()> {
    done.saved.then_some(()).ok_or(ErrorCode::SettingsUnsaved)
}

/// `~/.nanaho_timer.json`, on Linux `$XDG_CONFIG_HOME/NanahoTimer/settings.json`
/// (a relative value is ignored, as the XDG specification asks).
pub fn settings_path(linux: bool, xdg_config_home: Option<PathBuf>, home: &Path) -> PathBuf {
    if !linux {
        return home.join(".nanaho_timer.json");
    }
    xdg_config_home
        .filter(|path| path.is_absolute())
        .unwrap_or_else(|| home.join(".config"))
        .join("NanahoTimer/settings.json")
}

pub fn init(app: &AppHandle) -> HostResult<()> {
    let home = env::home_dir().ok_or(ErrorCode::Internal)?;
    let path = settings_path(
        cfg!(target_os = "linux"),
        env::var_os("XDG_CONFIG_HOME").map(PathBuf::from),
        &home,
    );
    let hour = u8::try_from(jiff::ZonedDateTime::now().hour()).unwrap_or(0);
    let seed = Seed::new(hour, sys_locale::get_locales());
    let store = Store::open(path, Box::new(OsDisk), seed);
    let pages = app.clone();
    let host = Arc::new(Host::new(store, move |push| {
        // A page that missed one gets the next: the edit itself stands.
        if let Err(error) = events::push(&pages, push) {
            eprintln!("settings push: {error}");
        }
    }));
    if !app.manage(Arc::clone(&host)) {
        return Err(ErrorCode::Internal);
    }
    host.keep_trying();
    Ok(())
}

pub(crate) fn host(app: &AppHandle) -> HostResult<Arc<Host>> {
    app.try_state::<Arc<Host>>()
        .map(|host| Arc::clone(&host))
        .ok_or(ErrorCode::NotReady)
}

/// Take no more edits and write what is pending.
pub fn shutdown(app: &AppHandle) {
    if host(app).is_ok_and(|host| !host.store.close()) {
        eprintln!("settings of this session were not saved");
    }
}

/// Call `listen(before, after, snapshot)` after every change of the settings,
/// also when a file that could not be read at launch is: the schedule, the
/// sync driver, the overlay's place, the native menus and title bars. It runs
/// outside the store's locks and must not write settings itself.
pub fn on_change(
    app: &AppHandle,
    listen: impl Fn(&Settings, &Settings, &SettingsSnapshot) + Send + Sync + 'static,
) -> HostResult<()> {
    host(app)?.on_change(listen);
    Ok(())
}

pub fn snapshot(app: &AppHandle) -> HostResult<SettingsSnapshot> {
    Ok(host(app)?.store.snapshot())
}

/// The settings as the live surfaces show them, drafts included.
pub fn live(app: &AppHandle) -> HostResult<Settings> {
    Ok(host(app)?.store.live())
}

/// The settings as stored.
pub fn stored(app: &AppHandle) -> HostResult<Settings> {
    Ok(host(app)?.store.settings())
}

/// Whether this session's edits are being written.
pub fn persistence(app: &AppHandle) -> HostResult<SettingsPersistence> {
    Ok(host(app)?.store.persistence())
}

/// Returns the settings after the edit and publishes them.
pub fn apply(app: &AppHandle, patch: Patch, commit: Commit) -> HostResult<SettingsSnapshot> {
    host(app)?.apply(patch, commit)
}

pub fn preview(app: &AppHandle, preview: SettingsPreview) -> HostResult<()> {
    host(app)?.preview(preview)
}

pub fn clear_preview(app: &AppHandle, field: PreviewField) -> HostResult<()> {
    host(app)?.clear_preview(field);
    Ok(())
}

/// The setup page is a new one: no drag of the last can still end.
pub fn clear_previews(app: &AppHandle) -> HostResult<()> {
    host(app)?.clear_previews();
    Ok(())
}

pub fn practice_records(app: &AppHandle) -> HostResult<PracticeRecords> {
    host(app)?.practice_records()
}

pub fn patch_practice_records(
    app: &AppHandle,
    patch: PracticePatch,
    client_id: Option<String>,
    seq: Option<u64>,
) -> HostResult<PracticePatchAck> {
    host(app)?.patch_practice_records_seq(patch, client_id, seq)
}

/// For the sync driver, when a round's report says to persist. No window
/// shows it, so none is told.
pub fn save_offset_cache(app: &AppHandle, cache: WarmCache) -> HostResult<()> {
    host(app)?.save_offset_cache(cache)
}

/// For the overlay window, after a finished drag, a reset or a lock.
pub fn save_placement(app: &AppHandle, edit: PlacementEdit) -> HostResult<()> {
    host(app)?.save_placement(edit)
}
