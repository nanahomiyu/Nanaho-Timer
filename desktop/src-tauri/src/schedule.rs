//! Which battle is next, in UTC, for the chosen local time.
//!
//! The core picks among the battles of yesterday, today and tomorrow and says
//! how long that choice holds (core contracts section 3). This module resolves
//! the three local times with the zone's rules.

use std::sync::{Mutex, PoisonError};

use jiff::{civil::Date, tz::TimeZone, Timestamp, ToSpan};
use nanaho_core::{
    boundaries as phase_boundaries, choose_battle_start_ms, parse_battle_time,
    schedule_needs_refresh, BattleTime,
};
use tauri::{AppHandle, Manager};

use crate::{
    dto::{Boundaries, ErrorCode},
    events::{self, Push},
    settings, sync_driver,
    zone::{self, Current},
    HostResult,
};

const NS_PER_MS: i64 = 1_000_000;

/// The canonical text of a battle time read from a settings file, or `None`
/// for text no release accepted. Live input takes only the core grammar.
///
/// 1.2.x also accepted any Unicode space, such as the narrow one macOS puts
/// before PM. Its forms are otherwise all in the core grammar.
pub fn migrate_battle_time(stored: &str) -> Option<String> {
    let spaced: String = stored
        .chars()
        .map(|c| match c {
            // The separators U+001C to U+001F were spaces to it too.
            '\u{1c}'..='\u{1f}' => ' ',
            c if c.is_whitespace() => ' ',
            c => c,
        })
        .collect();
    let time = parse_battle_time(&spaced).ok()?;
    Some(time.to_text().as_str().to_owned())
}

/// The instant of a local time, UTC ms. A time skipped by a daylight saving
/// change moves forward by the gap, a repeated one is the earlier. `None`
/// outside the range of the calendar.
pub fn local_instant_ms(day: Date, time: BattleTime, rules: &TimeZone) -> Option<i64> {
    let hour = i8::try_from(time.hour).ok()?;
    let minute = i8::try_from(time.minute).ok()?;
    rules
        .to_ambiguous_timestamp(day.at(hour, minute, 0, 0))
        .compatible()
        .ok()
        .map(Timestamp::as_millisecond)
}

/// The start of the battle that runs or comes next at `now_ms`.
pub fn resolve_battle_start_ms(time: BattleTime, rules: &TimeZone, now_ms: i64) -> i64 {
    let today = Timestamp::from_millisecond(now_ms)
        .ok()
        .map(|now| rules.to_datetime(now).date());
    let candidate = |days: i64, missing: i64| {
        today
            .and_then(|today| today.checked_add(days.days()).ok())
            .and_then(|day| local_instant_ms(day, time, rules))
            // The core never picks these two.
            .unwrap_or(missing)
    };
    choose_battle_start_ms(
        [
            candidate(-1, i64::MIN),
            candidate(0, i64::MAX),
            candidate(1, i64::MAX),
        ],
        now_ms,
    )
}

struct Chosen {
    battle_time: String,
    zone_revision: u64,
    computed_at_ms: i64,
    start_ms: i64,
}

/// The chosen battle, kept while the core says it holds.
#[derive(Default)]
pub struct Schedule {
    chosen: Option<Chosen>,
    last: Option<Boundaries>,
}

impl Schedule {
    /// The schedule when the raw clock reads `raw_ms`. The battle is chosen by
    /// the calibrated clock, the one the user sees; the zone's offset is the
    /// raw clock's. Its revision rises exactly when anything in it changes.
    pub fn at(
        &mut self,
        battle_time: &str,
        zone: &Current,
        raw_ms: i64,
        calibration_ms: i32,
    ) -> HostResult<Boundaries> {
        let now_ms = raw_ms.saturating_add(calibration_ms.into());
        let holds = self.chosen.as_ref().is_some_and(|chosen| {
            chosen.battle_time == battle_time
                && chosen.zone_revision == zone.revision
                && !schedule_needs_refresh(now_ms, chosen.computed_at_ms, chosen.start_ms)
        });
        if !holds {
            let time = parse_battle_time(battle_time).map_err(|_| ErrorCode::InvalidBattleTime)?;
            self.chosen = Some(Chosen {
                battle_time: battle_time.to_owned(),
                zone_revision: zone.revision,
                computed_at_ms: now_ms,
                start_ms: resolve_battle_start_ms(time, &zone.rules, now_ms),
            });
        }
        let chosen = self.chosen.as_ref().ok_or(ErrorCode::Internal)?;
        let phases = phase_boundaries(chosen.start_ms);
        // The offset now, not the battle's: they differ for up to a day
        // around a daylight saving change.
        let now = Timestamp::from_millisecond(raw_ms).unwrap_or_else(|_| Timestamp::now());
        let tz_offset_minutes = zone.offset_minutes(now);
        let mut boundaries = Boundaries {
            revision: self.last.as_ref().map_or(1, |last| last.revision),
            battle_time: chosen.battle_time.clone(),
            prep_start_utc_ms: phases.prep_start_ms,
            battle_start_utc_ms: phases.battle_start_ms,
            battle_end_utc_ms: phases.battle_end_ms,
            computed_at_utc_ms: chosen.computed_at_ms,
            tz_label: zone.label(tz_offset_minutes),
            tz_iana: zone.iana.clone(),
            tz_offset_minutes,
            detected_region: zone.detected_region().to_owned(),
        };
        if self.last.as_ref().is_some_and(|last| *last != boundaries) {
            boundaries.revision += 1;
        }
        self.last = Some(boundaries.clone());
        Ok(boundaries)
    }
}

/// Two schedules, since each keeps its battle by its own clock.
#[derive(Default)]
struct State {
    /// The windows', by the calibrated clock.
    shown: Mutex<Schedule>,
    /// The order stamps', by the raw one.
    stamped: Mutex<Schedule>,
}

pub fn init(app: &AppHandle) -> HostResult<()> {
    app.manage(State::default());
    Ok(())
}

/// One reading of the raw clock, Unix ns, and the battle that clock falls in:
/// calibration nudges what is shown, never an order's stamp.
pub fn capture(app: &AppHandle) -> HostResult<(i64, Boundaries)> {
    let state = app.try_state::<State>().ok_or(ErrorCode::NotReady)?;
    read(app, &state.stamped, false)
}

/// The settings are read inside: never call it while holding their lock.
fn read(
    app: &AppHandle,
    schedule: &Mutex<Schedule>,
    calibrated: bool,
) -> HostResult<(i64, Boundaries)> {
    // Everything is read under one hold, so a higher revision is never an
    // older schedule.
    let mut schedule = schedule.lock().unwrap_or_else(PoisonError::into_inner);
    let battle_time = settings::stored(app)?.battle_time;
    let zone = zone::current(app)?;
    let clock = sync_driver::clock(app)?;
    let raw_ns = clock.model().utc_ns(clock.mono_ns);
    let calibration_ms = if calibrated { clock.calibration_ms } else { 0 };
    let raw_ms = raw_ns.div_euclid(NS_PER_MS);
    let boundaries = schedule.at(&battle_time, &zone, raw_ms, calibration_ms)?;
    Ok((raw_ns, boundaries))
}

/// The live schedule, chosen again first if the clock left it.
pub fn boundaries(app: &AppHandle) -> HostResult<Boundaries> {
    let state = app.try_state::<State>().ok_or(ErrorCode::NotReady)?;
    read(app, &state.shown, true).map(|(_, boundaries)| boundaries)
}

/// Publish the schedule to every window: the zone changed, or the settings
/// store took a new battle time.
pub fn changed(app: &AppHandle) -> HostResult<()> {
    events::push(app, Push::BoundariesChanged(boundaries(app)?))
}
