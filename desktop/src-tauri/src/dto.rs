//! Wire contract for all four windows. The payload keys must match the
//! TypeScript definitions in `packages/shared/src/contracts`.
//!
//! Settings and clock model keys are snake_case, every other payload is
//! camelCase. Command arguments use the parameter names of `commands.rs`.

use serde::{de::DeserializeOwned, Deserialize, Deserializer, Serialize, Serializer};
use serde_json::{Map, Value};

use nanaho_core::sync::{ClockModel, State};

include!(concat!(env!("OUT_DIR"), "/command_contract.rs"));

/// Events the host sends, by window event name. `clock-changed` carries
/// [`ClockChange`], the others the payload their name says.
pub mod event {
    pub const CLOCK_CHANGED: &str = "clock-changed";
    pub const SYNC_STATUS: &str = "sync-status";
    pub const SETTINGS_CHANGED: &str = "settings-changed";
    pub const BOUNDARIES_CHANGED: &str = "boundaries-changed";
    pub const OVERLAY_STATE_CHANGED: &str = "overlay-state-changed";
    /// A [`super::SettingsPersistence`], to the setup window only.
    pub const SETTINGS_PERSISTENCE_CHANGED: &str = "settings-persistence-changed";
    /// A [`super::SettingsPreview`], to the overlay only.
    pub const SETTINGS_PREVIEW: &str = "settings-preview";
    /// Nothing but its arrival, to the setup window only.
    pub const TIMER_SIZE_ASKED: &str = "timer-size-asked";
    /// A [`super::PracticeRoundState`], to the setup window only.
    pub const PRACTICE_ROUND_CHANGED: &str = "practice-round-changed";
    /// A [`super::PracticeRecords`], to the practice window only (published
    /// after host-owned patches and after recovery from a blocked file).
    pub const PRACTICE_RECORDS_CHANGED: &str = "practice-records-changed";
    /// An [`super::OverlayCoveredState`], to the overlay window only (hidden
    /// and parked during a Battle Practice round).
    pub const OVERLAY_COVERED_CHANGED: &str = "overlay-covered-changed";
    /// An [`super::OverlayFrame`], to the overlay window only (pushed when a
    /// drag, reset or display change moves the window without a `fit_overlay`).
    pub const OVERLAY_FRAME_CHANGED: &str = "overlay-frame-changed";
    pub const ALL: &[&str] = &[
        CLOCK_CHANGED,
        SYNC_STATUS,
        SETTINGS_CHANGED,
        BOUNDARIES_CHANGED,
        OVERLAY_STATE_CHANGED,
        SETTINGS_PERSISTENCE_CHANGED,
        SETTINGS_PREVIEW,
        TIMER_SIZE_ASKED,
        PRACTICE_ROUND_CHANGED,
        PRACTICE_RECORDS_CHANGED,
        OVERLAY_COVERED_CHANGED,
        OVERLAY_FRAME_CHANGED,
    ];
}

/// JSON has no NaN or infinity; serde_json would write `null` where the page
/// expects a number, so such a payload fails instead.
fn finite<S: Serializer>(value: &f64, s: S) -> Result<S::Ok, S::Error> {
    if value.is_finite() {
        s.serialize_f64(*value)
    } else {
        Err(serde::ser::Error::custom("not a finite number"))
    }
}

/// i64 nanoseconds as a decimal string: a JS number holds only 53 bits.
mod ns {
    use super::*;

    pub fn serialize<S: Serializer>(value: &i64, s: S) -> Result<S::Ok, S::Error> {
        s.collect_str(value)
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<i64, D::Error> {
        let text = String::deserialize(d)?;
        match text.parse::<i64>() {
            Ok(value) if value.to_string() == text => Ok(value),
            _ => Err(serde::de::Error::custom("not a decimal i64")),
        }
    }
}

// ---------------------------------------------------------------- results

/// Why the host refused a request or could not answer it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ErrorCode {
    // The request was refused; nothing changed.
    InvalidValue,
    InvalidBattleTime,
    OffsetInvalid,
    InvalidUrl,
    /// A late preview or commit of a gesture that already moved on.
    StaleGesture,
    /// An order stamp or its schedule was replaced.
    StaleEpoch,
    /// A manual resync is already running.
    Busy,
    /// This session cannot do it (a compositor without pinning, say).
    Unsupported,
    /// Accepted for this session, but settings cannot be written now.
    SettingsUnsaved,
    // The host could not answer.
    NotReady,
    /// The calling window may not use this command.
    Forbidden,
    /// The calling window was already replaced.
    StaleWindow,
    ClockUnavailable,
    WindowFailed,
    Internal,
}

impl ErrorCode {
    /// A refusal is an answer (`{ok:false, code}`); the rest reject the call.
    pub const fn is_refusal(self) -> bool {
        matches!(
            self,
            ErrorCode::InvalidValue
                | ErrorCode::InvalidBattleTime
                | ErrorCode::OffsetInvalid
                | ErrorCode::InvalidUrl
                | ErrorCode::StaleGesture
                | ErrorCode::StaleEpoch
                | ErrorCode::Busy
                | ErrorCode::Unsupported
                | ErrorCode::SettingsUnsaved
        )
    }
}

/// What a rejected call carries.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct CommandError {
    pub code: ErrorCode,
}

impl From<ErrorCode> for CommandError {
    fn from(code: ErrorCode) -> Self {
        CommandError { code }
    }
}

impl std::fmt::Display for ErrorCode {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for ErrorCode {}

/// `{ok:true, ...T}` or `{ok:false, code}`.
#[derive(Clone, Debug, PartialEq)]
pub enum DomainResult<T> {
    Accepted(T),
    Refused(ErrorCode),
}

impl<T> DomainResult<T> {
    /// A refusal becomes an answer, a host failure stays an error.
    pub fn from_host(result: Result<T, ErrorCode>) -> Result<Self, CommandError> {
        match result {
            Ok(value) => Ok(DomainResult::Accepted(value)),
            Err(code) if code.is_refusal() => Ok(DomainResult::Refused(code)),
            Err(code) => Err(code.into()),
        }
    }
}

impl<T: Serialize> Serialize for DomainResult<T> {
    fn serialize<S: Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        #[derive(Serialize)]
        struct Accepted<'a, T> {
            ok: bool,
            #[serde(flatten)]
            value: &'a T,
        }
        #[derive(Serialize)]
        struct Refused {
            ok: bool,
            code: ErrorCode,
        }
        match self {
            DomainResult::Accepted(value) => Accepted { ok: true, value }.serialize(s),
            DomainResult::Refused(code) => Refused {
                ok: false,
                code: *code,
            }
            .serialize(s),
        }
    }
}

impl<'de, T: DeserializeOwned> Deserialize<'de> for DomainResult<T> {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        use serde::de::Error;
        let mut fields = Map::deserialize(d)?;
        match fields.remove("ok") {
            Some(Value::Bool(true)) => serde_json::from_value(Value::Object(fields))
                .map(DomainResult::Accepted)
                .map_err(D::Error::custom),
            Some(Value::Bool(false)) => {
                let code = fields.remove("code").unwrap_or(Value::Null);
                serde_json::from_value(code)
                    .map(DomainResult::Refused)
                    .map_err(D::Error::custom)
            }
            _ => Err(D::Error::custom("no boolean `ok`")),
        }
    }
}

/// An acknowledgment with nothing to add: `{ok:true}`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Ack {}

macro_rules! ack {
    ($($(#[$doc:meta])* $name:ident { $field:ident: $type:ty })*) => {$(
        $(#[$doc])*
        #[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
        #[serde(rename_all = "camelCase")]
        pub struct $name {
            pub $field: $type,
        }
    )*};
}

ack! {
    BattleTimeAck { battle_time: String }
    ScaleAck { scale: u32 }
    CalibrationAck { calibration_ms: i32 }
    OverlayFpsAck { overlay_fps: u32 }
    ShowMsAck { show_ms: bool }
    LookAck { look: StoredLook }
    RhythmAck { rhythm: Map<String, Value> }
    MascotAck { mascot: MascotPrefs }
}

/// Whether a Battle Practice round is currently playing, sent to Setup so
/// Nanaho stays quiet during a round.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct PracticeRoundState {
    pub active: bool,
}

/// Whether the floating overlay is temporarily hidden and parked while a
/// Battle Practice round runs, sent to the overlay window only.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct OverlayCoveredState {
    pub covered: bool,
}

/// The manual round a Re-sync started: the status that carries this number in
/// `manual_request_id` is its outcome.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ResyncAck {
    pub request_id: u64,
}

/// The overlay window's placement on its monitor's work area, in logical px
/// from the work area's top-left (one unit and one origin). Present when the
/// backend places the window; absent on compositors that own placement.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OverlayFrame {
    #[serde(serialize_with = "finite")]
    pub x: f64,
    #[serde(serialize_with = "finite")]
    pub y: f64,
    #[serde(serialize_with = "finite")]
    pub anchor_x: f64,
    #[serde(serialize_with = "finite")]
    pub anchor_y: f64,
    #[serde(serialize_with = "finite")]
    pub work_w: f64,
    #[serde(serialize_with = "finite")]
    pub work_h: f64,
}

/// The real visible timer box inside the fixed-size overlay window, in
/// logical px from the window's top-left. Used by the host to restrict
/// hit-testing/clipping (`SetWindowRgn` on Windows, `input_shape_combine_region`
/// on Linux) and to compute real-box drag anchors.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OverlayRegion {
    #[serde(serialize_with = "finite")]
    pub x: f64,
    #[serde(serialize_with = "finite")]
    pub y: f64,
    #[serde(serialize_with = "finite")]
    pub width: f64,
    #[serde(serialize_with = "finite")]
    pub height: f64,
}

impl OverlayRegion {
    pub fn checked(x: f64, y: f64, width: f64, height: f64) -> Result<Self, ErrorCode> {
        let sane_pos = |v: f64| v.is_finite() && (-1000.0..=OverlayFit::MAX.width).contains(&v);
        let sane_size = |v: f64| v.is_finite() && v > 0.0 && v <= OverlayFit::MAX.width;
        if !sane_pos(x) || !sane_pos(y) || !sane_size(width) || !sane_size(height) {
            return Err(ErrorCode::InvalidValue);
        }
        Ok(OverlayRegion {
            x,
            y,
            width,
            height,
        })
    }
}

/// The logical viewport size the host actually placed for `fit_overlay` (after
/// monitor clamping), plus optional work-area frame geometry so the page can
/// anchor a smaller picture inside a larger fixed window without any edge jump,
/// and whether the platform supports native window/input regions.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FitAck {
    #[serde(serialize_with = "finite")]
    pub width: f64,
    #[serde(serialize_with = "finite")]
    pub height: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub frame: Option<OverlayFrame>,
    #[serde(default)]
    pub region_available: bool,
}

// --------------------------------------------------------------- settings

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum SizeKey {
    Small,
    Medium,
    Large,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ThemeKey {
    Light,
    Dark,
    #[default]
    System,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SyncRegion {
    #[default]
    Detect,
    Cn,
    Hk,
    Mo,
    Jp,
    Tw,
    My,
    Au,
    Us,
    Global,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum LocaleTag {
    #[serde(rename = "en")]
    En,
    #[serde(rename = "zh-Hant")]
    ZhHant,
    #[serde(rename = "zh-Hans")]
    ZhHans,
    #[serde(rename = "ja")]
    Ja,
}

impl LocaleTag {
    pub const fn as_str(self) -> &'static str {
        match self {
            LocaleTag::En => "en",
            LocaleTag::ZhHant => "zh-Hant",
            LocaleTag::ZhHans => "zh-Hans",
            LocaleTag::Ja => "ja",
        }
    }
}

/// A look as stored: `-1` in a field means the built-in value.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct StoredLook {
    pub font: String,
    pub digit_rgba: i64,
    pub ground_rgba: i64,
    pub opacity_pct: i64,
}

impl Default for StoredLook {
    fn default() -> Self {
        StoredLook {
            font: "inter".to_owned(),
            digit_rgba: -1,
            ground_rgba: -1,
            opacity_pct: -1,
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Appearance {
    pub overlay: StoredLook,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MascotTopic {
    BattleTime,
    Size,
    Fps,
    ShowMs,
    Look,
    Advanced,
    Rhythm,
    Region,
    Calibration,
    Resync,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct MascotPrefs {
    pub shown: bool,
    pub voice: bool,
    pub seen: Vec<MascotTopic>,
}

/// The two toggles the setup screen writes; the seen set is the host's.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MascotPatch {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub shown: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub voice: Option<bool>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct SettingsSnapshot {
    /// Rises with every capture, taken under the lock mutations hold.
    pub revision: u64,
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
    /// The tracker's stored preferences, which only its page interprets.
    pub order_tracker: Value,
    pub appearance: Appearance,
    pub offset_layout: i32,
    pub offset_tags: i32,
    /// The core's rhythm config by field name.
    pub rhythm: Map<String, Value>,
    pub mascot: MascotPrefs,
    pub wizard_seen: String,
    pub wizard_upgrade: bool,
    /// The fields a gesture holds now, sorted, by their names in
    /// [`PreviewValues`]. Their values here are the stored ones: a live
    /// surface keeps the previews it has of these and drops the rest.
    #[serde(default)]
    pub active_draft_fields: Vec<String>,
}

/// Whether this session's edits reach the disk.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct SettingsPersistence {
    /// Rises with every change of the two flags.
    pub revision: u64,
    pub unsaved: bool,
    /// The file cannot even be read: `unsaved` until it can.
    pub blocked: bool,
}

/// An edit in progress: shown on the live surfaces, never stored. `seq` rises
/// within one gesture; empty `values` ends it.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct SettingsPreview {
    pub gesture: String,
    pub seq: u64,
    pub values: PreviewValues,
    /// The host's: a page drops a preview older than the settings it has.
    #[serde(default)]
    pub settings_revision: u64,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PreviewValues {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub overlay_scale: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub calibration_ms: Option<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub appearance: Option<Appearance>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rhythm: Option<Map<String, Value>>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PreviewField {
    OverlayScale,
    CalibrationMs,
}

/// Practice's three records, owned by the host and updated via [`PracticePatch`].
/// Absent until first saved.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PracticeRecords {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub revision: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub acked_client: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub acked_seq: Option<u64>,
    pub preferences: Option<Value>,
    pub history: Option<Value>,
    pub timer_spot: Option<Value>,
}

/// One incremental change to Battle Practice's stored records. The host merges
/// patches in order onto what is stored and publishes the resulting records.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(
    tag = "kind",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub enum PracticePatch {
    /// Merge one or more validated preference fields; untouched fields stay.
    Preferences { preferences: Map<String, Value> },
    /// Append one finished round; ignored if a round with `id` already exists.
    AppendRound { id: String, round: Value },
    /// Clear the stored round history.
    ClearHistory {},
    /// Set or clear (`null`) the saved practice timer position.
    TimerSpot { spot: Option<Value> },
    /// Atomic import of any subset of records (merges prefs and history, sets spot).
    Import {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        preferences: Option<Map<String, Value>>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        history: Option<Vec<Value>>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        timer_spot: Option<Value>,
    },
}

/// Authoritative practice records after applying a [`PracticePatch`].
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PracticePatchAck {
    pub records: PracticeRecords,
    pub added_rounds: usize,
}

// ------------------------------------------------------- clock and schedule

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Boundaries {
    pub revision: u64,
    pub battle_time: String,
    pub prep_start_utc_ms: i64,
    pub battle_start_utc_ms: i64,
    pub battle_end_utc_ms: i64,
    /// The calibrated clock at which this battle was chosen (the raw one in
    /// an order stamp's schedule).
    pub computed_at_utc_ms: i64,
    pub tz_label: String,
    pub tz_iana: String,
    pub tz_offset_minutes: i32,
    pub detected_region: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "UPPERCASE")]
pub enum SyncState {
    Unsynced,
    Holdover,
    Green,
    Yellow,
    Red,
}

impl From<State> for SyncState {
    fn from(state: State) -> Self {
        match state {
            State::Unsynced => SyncState::Unsynced,
            State::Holdover => SyncState::Holdover,
            State::Green => SyncState::Green,
            State::Yellow => SyncState::Yellow,
            State::Red => SyncState::Red,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum SyncKind {
    Auto,
    Manual,
    ManualFailed,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SyncStatus {
    pub state: SyncState,
    #[serde(serialize_with = "finite")]
    pub uncertainty_ms: f64,
    #[serde(serialize_with = "finite")]
    pub last_good_sync_age_ms: f64,
    pub accepted_servers: Vec<String>,
    pub provider_family: String,
    pub kind: SyncKind,
    /// The Re-sync request that `kind` answers. Never set while a newer
    /// manual round is outstanding.
    #[serde(default, rename = "manual_request_id")]
    pub manual_request_id: Option<u64>,
}

/// Which publication of the clock a window holds.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ClockChange {
    /// A new time source or a discontinuity: never filtered as noise.
    pub source_revision: u64,
    pub model_revision: u64,
    pub calibration_revision: u64,
}

/// One consistent capture of the disciplined clock. A window projects between
/// captures with the core's own `ClockModel::utc_ns`, exported to WASM as
///
/// ```ts
/// class ClockModel {
///   constructor(utcRef: bigint, monoRef: bigint, driftPpm: number,
///               slewStart: bigint, slewEnd: bigint, slewTotal: bigint);
///   utcNs(monoNs: bigint): bigint;
///   free(): void;
/// }
/// ```
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct ClockModelSnapshot {
    #[serde(with = "ns")]
    pub utc_ref: i64,
    #[serde(with = "ns")]
    pub mono_ref: i64,
    #[serde(serialize_with = "finite")]
    pub drift_ppm: f64,
    #[serde(with = "ns")]
    pub slew_start: i64,
    #[serde(with = "ns")]
    pub slew_end: i64,
    #[serde(with = "ns")]
    pub slew_total: i64,
    pub source_revision: u64,
    pub model_revision: u64,
    pub calibration_revision: u64,
    /// The host's monotonic clock at the capture.
    #[serde(with = "ns")]
    pub mono_ns: i64,
    /// The model at `mono_ns`, without calibration.
    #[serde(serialize_with = "finite")]
    pub raw_utc_ms: f64,
    pub calibration_ms: i32,
}

impl ClockModelSnapshot {
    pub fn capture(
        model: ClockModel,
        change: ClockChange,
        mono_ns: i64,
        calibration_ms: i32,
    ) -> Self {
        ClockModelSnapshot {
            utc_ref: model.utc_ref,
            mono_ref: model.mono_ref,
            drift_ppm: model.drift_ppm,
            slew_start: model.slew_start,
            slew_end: model.slew_end,
            slew_total: model.slew_total,
            source_revision: change.source_revision,
            model_revision: change.model_revision,
            calibration_revision: change.calibration_revision,
            mono_ns,
            raw_utc_ms: model.utc_ns(mono_ns) as f64 / 1e6,
            calibration_ms,
        }
    }

    pub fn model(&self) -> ClockModel {
        ClockModel {
            utc_ref: self.utc_ref,
            mono_ref: self.mono_ref,
            drift_ppm: self.drift_ppm,
            slew_start: self.slew_start,
            slew_end: self.slew_end,
            slew_total: self.slew_total,
        }
    }
}

// ---------------------------------------------------------------- windows

/// The four windows. The label is the whole identity: capabilities name it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Role {
    Setup,
    Overlay,
    Orders,
    Practice,
}

impl Role {
    pub const ALL: [Role; 4] = [Role::Setup, Role::Overlay, Role::Orders, Role::Practice];

    pub const fn label(self) -> &'static str {
        match self {
            Role::Setup => "setup",
            Role::Overlay => "overlay",
            Role::Orders => "orders",
            Role::Practice => "practice",
        }
    }

    pub fn from_label(label: &str) -> Option<Role> {
        Role::ALL.into_iter().find(|role| role.label() == label)
    }

    /// The page this window loads.
    pub const fn page(self) -> &'static str {
        match self {
            Role::Setup => "setup.html",
            Role::Overlay => "overlay.html",
            Role::Orders => "orders.html",
            Role::Practice => "practice.html",
        }
    }

    /// The commands this window may call, besides [`COMMON_COMMANDS`].
    pub const fn commands(self) -> &'static [&'static str] {
        match self {
            Role::Setup => SETUP_COMMANDS,
            Role::Overlay => OVERLAY_COMMANDS,
            Role::Orders => ORDERS_COMMANDS,
            Role::Practice => PRACTICE_COMMANDS,
        }
    }

    pub fn may_call(self, command: &str) -> bool {
        COMMON_COMMANDS.contains(&command) || self.commands().contains(&command)
    }
}

/// The answer to `window_ready`: which life of the window this page is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WindowReady {
    pub role: Role,
    pub incarnation: u64,
}

/// The overlay's measured box in logical px, as `fit_overlay` receives it.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct OverlayFit {
    pub width: f64,
    pub height: f64,
}

impl OverlayFit {
    pub const MIN: OverlayFit = OverlayFit {
        width: 40.0,
        height: 16.0,
    };
    pub const MAX: OverlayFit = OverlayFit {
        width: 2400.0,
        height: 1200.0,
    };

    /// The report clamped to the safe range; a box that is not a finite,
    /// positive size is refused.
    pub fn checked(width: f64, height: f64) -> Result<Self, ErrorCode> {
        let sane = |v: f64| v.is_finite() && v > 0.0;
        if !sane(width) || !sane(height) {
            return Err(ErrorCode::InvalidValue);
        }
        Ok(OverlayFit {
            width: width.clamp(Self::MIN.width, Self::MAX.width),
            height: height.clamp(Self::MIN.height, Self::MAX.height),
        })
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OverlayState {
    pub active: bool,
    /// Publication number; a page applies only a higher one.
    pub seq: u64,
    pub pinned: bool,
    pub locked: bool,
    /// False where the session cannot pass clicks through.
    pub lock_available: bool,
    /// False where only the compositor places and stacks windows (Wayland
    /// without layer-shell): no reset and no pin.
    pub place_available: bool,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Bootstrap {
    pub settings: SettingsSnapshot,
    pub sync: SyncStatus,
    pub boundaries: Boundaries,
    pub overlay_active: bool,
    pub overlay_seq: u64,
    pub overlay_pinned: bool,
    pub overlay_locked: bool,
    pub overlay_lock_available: bool,
    pub overlay_place_available: bool,
    /// True where the host supports native window/input clip regions
    /// (`SetWindowRgn` on Windows, `input_shape_combine_region` on Linux X11 /
    /// LayerShell) so the overlay can stay at its 300%-max size across scale
    /// edits without resizing the window.
    #[serde(default)]
    pub overlay_region_available: bool,
    /// True while the floating overlay is temporarily hidden during a Battle
    /// Practice round, so the overlay recovers its cover state on visibility.
    #[serde(default)]
    pub overlay_covered: bool,
    /// Settings could not be read or written: this session's edits are not kept.
    pub settings_unsaved: bool,
    /// Orders `settings_unsaved` against `settings-persistence-changed`.
    #[serde(default, rename = "settings_persistence_revision")]
    pub settings_persistence_revision: u64,
}

// ----------------------------------------------------------- order tracker

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum OrderLayout {
    Tiles,
    List,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct SidePrefs {
    pub deck: Vec<i64>,
    pub recent: Vec<i64>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct OrderPrefs {
    pub us: SidePrefs,
    pub enemy: SidePrefs,
    pub layout: OrderLayout,
}

/// Prefs as the tracker page hands them over. `seq` grows with every edit of
/// one page, since calls in flight together may arrive in any order; without
/// it they count as the newest.
#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
pub struct OrderPrefsEdit {
    #[serde(flatten)]
    pub prefs: OrderPrefs,
    #[serde(default)]
    pub seq: Option<u64>,
}

/// What the tracker page reads once. It loads the catalogue itself, from the
/// bundled `orders/orders.json`.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct OrdersContext {
    pub prefs: OrderPrefs,
    /// The match a page handed over last (`keep_order_match`), unread.
    #[serde(rename = "match")]
    pub kept_match: Option<String>,
}

/// One reading of the raw clock and the battle it falls in, taken together.
/// The page's match schedule is `start - 180 s ..= start + 900 s`.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OrderStamp {
    #[serde(serialize_with = "finite")]
    pub raw_utc_ms: f64,
    pub battle_start_utc_ms: i64,
    /// The tracker window's incarnation: a stamp from an older one is stale.
    pub epoch: u64,
    pub schedule_revision: u64,
}

#[cfg(test)]
mod tests {
    use std::{collections::BTreeSet, fmt::Debug, fs, path::PathBuf};

    use serde_json::json;

    use super::*;

    fn repo(path: &str) -> String {
        let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../..")
            .join(path);
        fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()))
    }

    /// Member names of `export interface <name>` (top level only) and whether
    /// each is a method.
    fn interface(source: &str, name: &str) -> BTreeSet<String> {
        let head = format!("export interface {name} {{\n");
        let start = source.find(&head).unwrap_or_else(|| panic!("no {name}")) + head.len();
        let body = &source[start..];
        let body = &body[..body.find("\n}").expect("closing brace")];
        body.lines()
            .filter_map(|line| line.strip_prefix("  "))
            .filter(|line| line.starts_with(|c: char| c.is_ascii_alphabetic()))
            .map(|line| {
                line.chars()
                    .take_while(|c| c.is_ascii_alphanumeric() || *c == '_')
                    .collect()
            })
            .collect()
    }

    fn keys<T: Serialize>(value: &T) -> BTreeSet<String> {
        match serde_json::to_value(value).expect("serializes") {
            Value::Object(map) => map.keys().cloned().collect(),
            other => panic!("not an object: {other}"),
        }
    }

    fn set(names: &[&str]) -> BTreeSet<String> {
        names.iter().map(|n| (*n).to_owned()).collect()
    }

    fn round_trip<T: Serialize + DeserializeOwned + PartialEq + Debug>(value: &T) {
        let text = serde_json::to_string(value).expect("serializes");
        assert_eq!(
            &serde_json::from_str::<T>(&text).expect("parses"),
            value,
            "{text}"
        );
    }

    /// The string members of `export type <name> = "a" | "b"`, against every
    /// value of the Rust enum.
    fn assert_union<T: Serialize + DeserializeOwned + PartialEq + Debug>(
        source: &str,
        name: &str,
        values: &[T],
    ) {
        let head = format!("export type {name} =");
        let start = source.find(&head).unwrap_or_else(|| panic!("no {name}")) + head.len();
        let body = &source[start..start + source[start..].find(';').expect("semicolon")];
        assert_values(body, values);
    }

    fn assert_values<T: Serialize + DeserializeOwned + PartialEq + Debug>(
        union: &str,
        values: &[T],
    ) {
        let expected: BTreeSet<String> = union
            .split('"')
            .skip(1)
            .step_by(2)
            .map(str::to_owned)
            .collect();
        let actual: BTreeSet<String> = values
            .iter()
            .map(|v| match serde_json::to_value(v).expect("serializes") {
                Value::String(s) => s,
                other => panic!("not a string: {other}"),
            })
            .collect();
        assert_eq!(actual, expected);
        values.iter().for_each(round_trip);
    }

    fn settings() -> SettingsSnapshot {
        SettingsSnapshot {
            revision: 7,
            battle_time: "21:00".to_owned(),
            overlay_size: SizeKey::Small,
            overlay_scale: 125,
            locale: LocaleTag::ZhHant,
            theme: ThemeKey::System,
            advanced_mode_enabled: true,
            offsets_ms: vec![-4000, 7000],
            calibration_ms: -15,
            overlay_fps: 10,
            show_ms: true,
            sync_region: SyncRegion::Detect,
            order_tracker: json!({"us": {"deck": [1]}}),
            appearance: Appearance::default(),
            offset_layout: 0,
            offset_tags: 1,
            rhythm: json!({"version": 2, "targets": [165]})
                .as_object()
                .cloned()
                .expect("object"),
            mascot: MascotPrefs {
                shown: true,
                voice: false,
                seen: vec![MascotTopic::BattleTime, MascotTopic::ShowMs],
            },
            wizard_seen: "2.0.0".to_owned(),
            wizard_upgrade: false,
            active_draft_fields: vec!["calibration_ms".to_owned()],
        }
    }

    fn sync() -> SyncStatus {
        SyncStatus {
            state: SyncState::Green,
            uncertainty_ms: 4.125,
            last_good_sync_age_ms: 1500.5,
            accepted_servers: vec!["time.cloudflare.com".to_owned()],
            provider_family: "auto".to_owned(),
            kind: SyncKind::ManualFailed,
            manual_request_id: Some(3),
        }
    }

    fn schedule() -> Boundaries {
        Boundaries {
            revision: 3,
            battle_time: "21:00".to_owned(),
            prep_start_utc_ms: 1_782_305_820_000,
            battle_start_utc_ms: 1_782_306_000_000,
            battle_end_utc_ms: 1_782_306_900_000,
            computed_at_utc_ms: 1_782_300_000_123,
            tz_label: "UTC+08:00 · Asia/Hong_Kong".to_owned(),
            tz_iana: "Asia/Hong_Kong".to_owned(),
            tz_offset_minutes: 480,
            detected_region: "hk".to_owned(),
        }
    }

    fn bootstrap() -> Bootstrap {
        Bootstrap {
            settings: settings(),
            sync: sync(),
            boundaries: schedule(),
            overlay_active: true,
            overlay_seq: 9,
            overlay_pinned: true,
            overlay_locked: false,
            overlay_lock_available: true,
            overlay_place_available: true,
            overlay_region_available: true,
            overlay_covered: false,
            settings_unsaved: false,
            settings_persistence_revision: 1,
        }
    }

    #[test]
    fn payload_keys_are_the_shared_contract_keys() {
        let dto = repo("packages/shared/src/contracts/dto.ts");
        // What only this host sends, whether or not the shared type names it.
        let with = |shared: BTreeSet<String>, own: &[&str]| -> BTreeSet<String> {
            shared.into_iter().chain(set(own)).collect()
        };
        assert_eq!(
            keys(&settings()),
            with(
                interface(&dto, "SettingsSnapshot"),
                &["active_draft_fields"]
            )
        );
        assert_eq!(keys(&schedule()), interface(&dto, "Boundaries"));
        assert_eq!(
            keys(&sync()),
            with(interface(&dto, "SyncStatus"), &["manual_request_id"])
        );
        assert_eq!(keys(&settings().mascot), interface(&dto, "MascotPrefs"));
        assert_eq!(keys(&SidePrefs::default()), interface(&dto, "SidePrefs"));

        let looks = repo("packages/shared/src/timer/customization.ts");
        assert_eq!(
            keys(&StoredLook::default()),
            interface(&looks, "StoredLook")
        );

        let ports = repo("packages/shared/src/contracts/ports.ts");
        let preview = SettingsPreview {
            gesture: "g".to_owned(),
            seq: 1,
            values: PreviewValues::default(),
            settings_revision: 4,
        };
        assert_eq!(
            keys(&preview),
            with(interface(&ports, "SettingsPreview"), &["settings_revision"])
        );

        // The desktop's own additions to the bootstrap, and nothing else.
        let own = [
            "overlayLocked",
            "overlayLockAvailable",
            "overlayPlaceAvailable",
            "settingsUnsaved",
            "settings_persistence_revision",
        ];
        assert_eq!(keys(&bootstrap()), with(interface(&dto, "Bootstrap"), &own));
    }

    #[test]
    fn closed_choices_are_the_shared_contract_choices() {
        let dto = repo("packages/shared/src/contracts/dto.ts");
        use MascotTopic as M;
        use SyncRegion as R;
        assert_union(
            &dto,
            "MascotTopic",
            &[
                M::BattleTime,
                M::Size,
                M::Fps,
                M::ShowMs,
                M::Look,
                M::Advanced,
                M::Rhythm,
                M::Region,
                M::Calibration,
                M::Resync,
            ],
        );
        assert_union(
            &dto,
            "SyncRegion",
            &[
                R::Detect,
                R::Cn,
                R::Hk,
                R::Mo,
                R::Jp,
                R::Tw,
                R::My,
                R::Au,
                R::Us,
                R::Global,
            ],
        );
        assert_union(
            &dto,
            "ThemeKey",
            &[ThemeKey::Light, ThemeKey::Dark, ThemeKey::System],
        );
        assert_union(
            &dto,
            "SizeKey",
            &[SizeKey::Small, SizeKey::Medium, SizeKey::Large],
        );
        assert_union(
            &dto,
            "OrderLayout",
            &[OrderLayout::Tiles, OrderLayout::List],
        );
        let member = |name: &str| {
            let status = &dto[dto.find("export interface SyncStatus").expect("SyncStatus")..];
            let line = &status[status.find(&format!("  {name}: ")).expect("member")..];
            line[..line.find(';').expect("semicolon")].to_owned()
        };
        assert_values(
            &member("state"),
            &[
                SyncState::Unsynced,
                SyncState::Holdover,
                SyncState::Green,
                SyncState::Yellow,
                SyncState::Red,
            ],
        );
        assert_values(
            &member("kind"),
            &[SyncKind::Auto, SyncKind::Manual, SyncKind::ManualFailed],
        );
        assert_union(
            &repo("packages/shared/src/contracts/settings.ts"),
            "LocaleTag",
            &[
                LocaleTag::En,
                LocaleTag::ZhHant,
                LocaleTag::ZhHans,
                LocaleTag::Ja,
            ],
        );
        assert_union(
            &repo("packages/shared/src/contracts/ports.ts"),
            "PreviewField",
            &[PreviewField::OverlayScale, PreviewField::CalibrationMs],
        );
    }

    #[test]
    fn sync_states_are_the_core_names() {
        for state in [
            State::Unsynced,
            State::Holdover,
            State::Green,
            State::Yellow,
            State::Red,
        ] {
            assert_eq!(
                serde_json::to_value(SyncState::from(state)).expect("serializes"),
                state.name()
            );
        }
    }

    /// Every host method is a command here or handled without the host.
    #[test]
    fn commands_cover_the_shared_port() {
        const PAGE_ONLY: &[&str] = &[
            "clock_projector",
            "close_overlay_menu",
            "resize_overlay_menu",
            "orders_bootstrap",
            "order_activate",
            "order_remove",
            "order_move",
            "order_undo",
            "order_redo",
            "order_clear_all",
            "order_new_match",
            "order_set_layout",
            "order_set_deck",
        ];
        for group in [
            COMMON_COMMANDS,
            SETUP_COMMANDS,
            OVERLAY_COMMANDS,
            ORDERS_COMMANDS,
            PRACTICE_COMMANDS,
        ] {
            assert_eq!(
                set(group).len(),
                group.len(),
                "a command is listed twice in a group"
            );
        }
        let all: BTreeSet<&str> = [
            COMMON_COMMANDS,
            SETUP_COMMANDS,
            OVERLAY_COMMANDS,
            ORDERS_COMMANDS,
            PRACTICE_COMMANDS,
        ]
        .into_iter()
        .flatten()
        .copied()
        .collect();
        for method in interface(&repo("packages/shared/src/contracts/ports.ts"), "HostApi") {
            let name = method.as_str();
            assert_ne!(all.contains(name), PAGE_ONLY.contains(&name), "{name}");
        }
    }

    #[test]
    fn payloads_round_trip() {
        round_trip(&bootstrap());
        round_trip(&OverlayState {
            active: true,
            seq: 4,
            pinned: true,
            locked: true,
            lock_available: true,
            place_available: true,
        });
        round_trip(&PracticeRecords {
            revision: Some(5),
            acked_client: Some("page-1".to_owned()),
            acked_seq: Some(2),
            preferences: Some(json!({"minutes": 3})),
            history: Some(json!([])),
            timer_spot: None,
        });
        round_trip(&OverlayRegion {
            x: 172.0,
            y: 0.0,
            width: 171.0,
            height: 39.0,
        });
        assert!(OverlayRegion::checked(0.0, 0.0, 171.0, 39.0).is_ok());
        assert_eq!(
            OverlayRegion::checked(0.0, 0.0, 0.0, 39.0),
            Err(ErrorCode::InvalidValue)
        );
        assert_eq!(
            OverlayRegion::checked(f64::NAN, 0.0, 100.0, 39.0),
            Err(ErrorCode::InvalidValue)
        );
        round_trip(&FitAck {
            width: 513.0,
            height: 117.0,
            frame: Some(OverlayFrame {
                x: 0.0,
                y: 10.0,
                anchor_x: 100.0,
                anchor_y: 10.0,
                work_w: 1920.0,
                work_h: 1080.0,
            }),
            region_available: true,
        });
        round_trip(&PracticePatch::AppendRound {
            id: "r-1".to_owned(),
            round: json!({"at": 1}),
        });
        round_trip(&PracticePatch::ClearHistory {});
        round_trip(&PracticePatch::Import {
            preferences: Some(json!({"minutes": 5}).as_object().cloned().expect("obj")),
            history: None,
            timer_spot: Some(json!({"x": 1, "y": 2})),
        });
        round_trip(&OrdersContext {
            prefs: OrderPrefs {
                us: SidePrefs {
                    deck: vec![1, 2],
                    recent: vec![3],
                },
                enemy: SidePrefs::default(),
                layout: OrderLayout::List,
            },
            kept_match: Some("{}".to_owned()),
        });
        round_trip(&SettingsPreview {
            gesture: "g1".to_owned(),
            seq: 2,
            values: PreviewValues {
                overlay_scale: Some(130),
                ..PreviewValues::default()
            },
            settings_revision: 8,
        });
        round_trip(&WindowReady {
            role: Role::Orders,
            incarnation: 2,
        });
    }

    #[test]
    fn overlay_and_window_keys() {
        assert_eq!(
            keys(&OverlayState::default()),
            set(&[
                "active",
                "seq",
                "pinned",
                "locked",
                "lockAvailable",
                "placeAvailable"
            ])
        );
        assert_eq!(keys(&OverlayFit::MIN), set(&["width", "height"]));
        assert_eq!(
            keys(&PracticeRecords::default()),
            set(&["preferences", "history", "timerSpot"])
        );
    }

    #[test]
    fn persistence_and_resync_wire_form() {
        let state = SettingsPersistence {
            revision: 2,
            unsaved: true,
            blocked: false,
        };
        assert_eq!(
            serde_json::to_value(state).expect("serializes"),
            json!({"revision": 2, "unsaved": true, "blocked": false})
        );
        round_trip(&state);
        let started = DomainResult::Accepted(ResyncAck { request_id: 7 });
        assert_eq!(
            serde_json::to_value(&started).expect("serializes"),
            json!({"ok": true, "request_id": 7})
        );
        // A page sends its previews without the host's number.
        let sent = json!({"gesture": "g", "seq": 1, "values": {}});
        let preview: SettingsPreview = serde_json::from_value(sent).expect("parses");
        assert_eq!(preview.settings_revision, 0);
    }

    #[test]
    fn order_stamp_wire_form() {
        let stamp = OrderStamp {
            raw_utc_ms: 1_782_306_010_250.5,
            battle_start_utc_ms: 1_782_306_000_000,
            epoch: 2,
            schedule_revision: 11,
        };
        assert_eq!(
            serde_json::to_value(stamp).expect("serializes"),
            json!({
                "rawUtcMs": 1_782_306_010_250.5,
                "battleStartUtcMs": 1_782_306_000_000_i64,
                "epoch": 2,
                "scheduleRevision": 11,
            })
        );
        round_trip(&stamp);
    }

    #[test]
    fn clock_model_nanoseconds_are_exact_strings() {
        let model = ClockModel {
            utc_ref: 1_782_306_010_250_123_457,
            mono_ref: -9_007_199_254_740_993,
            drift_ppm: 0.1 + 0.2,
            slew_start: i64::MIN,
            slew_end: i64::MAX,
            slew_total: -4_000_000,
        };
        let change = ClockChange {
            source_revision: 1,
            model_revision: 2,
            calibration_revision: 3,
        };
        let snapshot = ClockModelSnapshot::capture(model, change, 5, -15);
        let wire = serde_json::to_value(snapshot).expect("serializes");
        assert_eq!(wire["utc_ref"], "1782306010250123457");
        assert_eq!(wire["mono_ref"], "-9007199254740993");
        assert_eq!(wire["slew_start"], "-9223372036854775808");
        assert_eq!(wire["slew_end"], "9223372036854775807");
        assert_eq!(wire["slew_total"], "-4000000");
        assert_eq!(wire["mono_ns"], "5");
        assert_eq!(
            keys(&snapshot),
            set(&[
                "utc_ref",
                "mono_ref",
                "drift_ppm",
                "slew_start",
                "slew_end",
                "slew_total",
                "source_revision",
                "model_revision",
                "calibration_revision",
                "mono_ns",
                "raw_utc_ms",
                "calibration_ms",
            ])
        );
        round_trip(&snapshot);
        assert_eq!(snapshot.model(), model);
        assert_eq!(snapshot.raw_utc_ms, model.utc_ns(5) as f64 / 1e6);
    }

    #[test]
    fn clock_model_refuses_inexact_nanoseconds() {
        let good = serde_json::to_value(ClockModelSnapshot::capture(
            ClockModel::bootstrap(1, 2),
            ClockChange::default(),
            1,
            0,
        ))
        .expect("serializes");
        for bad in [
            json!(2),
            json!("2.0"),
            json!("+2"),
            json!("02"),
            json!(""),
            json!("9223372036854775808"),
        ] {
            let mut wire = good.clone();
            wire["utc_ref"] = bad.clone();
            assert!(
                serde_json::from_value::<ClockModelSnapshot>(wire).is_err(),
                "{bad}"
            );
        }
    }

    #[test]
    fn a_number_that_json_cannot_hold_is_an_error() {
        for bad in [f64::NAN, f64::INFINITY] {
            let status = SyncStatus {
                uncertainty_ms: bad,
                ..sync()
            };
            assert!(serde_json::to_string(&status).is_err());
        }
    }

    #[test]
    fn domain_results_are_flat() {
        let accepted = DomainResult::Accepted(CalibrationAck { calibration_ms: 5 });
        assert_eq!(
            serde_json::to_value(&accepted).expect("serializes"),
            json!({"ok": true, "calibrationMs": 5})
        );
        round_trip(&accepted);

        let refused = DomainResult::<CalibrationAck>::Refused(ErrorCode::InvalidBattleTime);
        assert_eq!(
            serde_json::to_value(&refused).expect("serializes"),
            json!({"ok": false, "code": "invalid_battle_time"})
        );
        round_trip(&refused);

        let done = DomainResult::Accepted(Ack {});
        assert_eq!(
            serde_json::to_value(&done).expect("serializes"),
            json!({"ok": true})
        );
        round_trip(&done);

        for bad in [json!({}), json!({"ok": true}), json!({"ok": false})] {
            assert!(serde_json::from_value::<DomainResult<ScaleAck>>(bad).is_err());
        }
    }

    #[test]
    fn only_refusals_are_answers() {
        assert_eq!(
            DomainResult::<Ack>::from_host(Err(ErrorCode::Busy)),
            Ok(DomainResult::Refused(ErrorCode::Busy))
        );
        assert_eq!(
            DomainResult::<Ack>::from_host(Err(ErrorCode::NotReady)),
            Err(CommandError {
                code: ErrorCode::NotReady
            })
        );
    }

    #[test]
    fn overlay_fit_is_bounded() {
        assert_eq!(
            OverlayFit::checked(1.0, 9000.0),
            Ok(OverlayFit {
                width: 40.0,
                height: 1200.0
            })
        );
        for bad in [f64::NAN, f64::INFINITY, 0.0, -5.0] {
            assert_eq!(OverlayFit::checked(bad, 50.0), Err(ErrorCode::InvalidValue));
            assert_eq!(OverlayFit::checked(50.0, bad), Err(ErrorCode::InvalidValue));
        }
    }

    #[test]
    fn preview_values_take_no_other_field() {
        assert!(serde_json::from_value::<PreviewValues>(json!({"theme": "dark"})).is_err());
        assert!(serde_json::from_value::<MascotPatch>(json!({"seen": []})).is_err());
    }
}
