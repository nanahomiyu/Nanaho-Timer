//! The order tracker's host half: clock stamps and stored preferences. The
//! page owns the match and resolves the orders; the host only keeps the running
//! one, as text it never reads, for the next page.

use std::sync::{
    atomic::{AtomicU64, Ordering},
    Arc, Mutex, MutexGuard, PoisonError,
};

use serde_json::Value;
use tauri::{AppHandle, Manager};

use nanaho_core::schedule_needs_refresh;

use crate::{
    dto::{Boundaries, ErrorCode, OrderPrefsEdit, OrderStamp, OrdersContext},
    migration, platform, schedule,
    settings::{self, Host},
    HostResult,
};

#[derive(Debug, Default)]
pub struct Tracker {
    /// Which life of the tracker window is the current one; 0 while closed.
    current: AtomicU64,
    taken: Mutex<Taken>,
    kept: Mutex<Kept>,
}

/// The match the newest page handed over last. It outlives the window and ends
/// with the app.
#[derive(Debug, Default)]
struct Kept {
    from: Taken,
    text: Option<String>,
}

/// 200 undo steps of about 25 orders are 100 KB.
const KEPT_MATCH_MAX: usize = 1 << 20;

/// The newest prefs edit taken, and from which life. It outlives the window:
/// an edit sent just before the close still counts.
#[derive(Debug, Default)]
struct Taken {
    life: u64,
    seq: u64,
}

impl Taken {
    /// Each life counts its edits from the start.
    fn enter(&mut self, life: u64) -> HostResult<()> {
        if life < self.life {
            return Err(ErrorCode::StaleWindow);
        }
        if life > self.life {
            *self = Taken { life, seq: 0 };
        }
        Ok(())
    }
}

impl Tracker {
    /// The window of `incarnation` exists. An older one arriving late changes
    /// nothing.
    pub fn open(&self, incarnation: u64) {
        self.current.fetch_max(incarnation, Ordering::AcqRel);
        let _ = self.taken().enter(incarnation);
    }

    fn taken(&self) -> MutexGuard<'_, Taken> {
        self.taken.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// A page of this life starts, maybe after a reload, and numbers its edits
    /// from the start again.
    pub fn page_started(&self, incarnation: u64) -> HostResult<()> {
        let mut taken = self.taken();
        taken.enter(incarnation)?;
        taken.seq = 0;
        Ok(())
    }

    /// Run `accept` if this edit is the newest of the newest life, and `None`
    /// if a newer one was already taken. Edits are taken one at a time, so
    /// `accept` must not wait for the disk.
    fn take<T>(
        &self,
        incarnation: u64,
        seq: Option<u64>,
        accept: impl FnOnce() -> HostResult<T>,
    ) -> HostResult<Option<T>> {
        let mut taken = self.taken();
        taken.enter(incarnation)?;
        if seq.is_some_and(|seq| seq <= taken.seq) {
            return Ok(None);
        }
        let accepted = accept()?;
        taken.seq = seq.unwrap_or(taken.seq);
        Ok(Some(accepted))
    }

    fn kept(&self) -> MutexGuard<'_, Kept> {
        self.kept.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// A page of this life starts: the match it goes on with. It numbers what
    /// it hands over from the start again.
    pub fn kept_match(&self, incarnation: u64) -> HostResult<Option<String>> {
        let mut kept = self.kept();
        kept.from.enter(incarnation)?;
        kept.from.seq = 0;
        Ok(kept.text.clone())
    }

    /// Keep this match instead, unless a newer page or a later call already
    /// handed one over.
    pub fn keep_match(&self, incarnation: u64, seq: u64, text: Option<String>) -> HostResult<()> {
        if text
            .as_ref()
            .is_some_and(|text| text.len() > KEPT_MATCH_MAX)
        {
            return Err(ErrorCode::InvalidValue);
        }
        let mut kept = self.kept();
        kept.from.enter(incarnation)?;
        if seq > kept.from.seq {
            kept.from.seq = seq;
            kept.text = text;
        }
        Ok(())
    }

    /// The window of `incarnation` is gone, unless a new one replaced it.
    pub fn close(&self, incarnation: u64) {
        let _ = self
            .current
            .compare_exchange(incarnation, 0, Ordering::AcqRel, Ordering::Acquire);
    }

    fn epoch(&self) -> HostResult<u64> {
        match self.current.load(Ordering::Acquire) {
            0 => Err(ErrorCode::StaleWindow),
            epoch => Ok(epoch),
        }
    }

    /// One atomic capture of `(raw_ns, Boundaries)` paired with this tracker's
    /// incarnation.
    pub fn stamp_captured(
        &self,
        capture: impl FnOnce() -> HostResult<(i64, Boundaries)>,
    ) -> HostResult<OrderStamp> {
        let epoch = self.epoch()?;
        let (raw_ns, boundaries) = capture()?;
        let raw_utc_ms = raw_ns as f64 / 1e6;
        if !raw_utc_ms.is_finite() {
            return Err(ErrorCode::ClockUnavailable);
        }
        if schedule_needs_refresh(
            raw_ns.div_euclid(1_000_000),
            boundaries.computed_at_utc_ms,
            boundaries.battle_start_utc_ms,
        ) {
            return Err(ErrorCode::StaleEpoch);
        }
        if self.epoch()? != epoch {
            return Err(ErrorCode::StaleWindow);
        }
        Ok(OrderStamp {
            raw_utc_ms,
            battle_start_utc_ms: boundaries.battle_start_utc_ms,
            epoch,
            schedule_revision: boundaries.revision,
        })
    }

    /// The raw clock and the battle it falls in, read as one: the schedule
    /// before and after the clock must be the same, and hold at that instant.
    pub fn stamp(
        &self,
        raw_utc_ms: impl Fn() -> HostResult<f64>,
        boundaries: impl Fn() -> HostResult<Boundaries>,
    ) -> HostResult<OrderStamp> {
        const TRIES: usize = 4;
        let epoch = self.epoch()?;
        let mut before = boundaries()?;
        for _ in 0..TRIES {
            let raw = raw_utc_ms()?;
            if !raw.is_finite() {
                return Err(ErrorCode::ClockUnavailable);
            }
            let after = boundaries()?;
            let holds = before.revision == after.revision
                && !schedule_needs_refresh(
                    raw.floor() as i64,
                    after.computed_at_utc_ms,
                    after.battle_start_utc_ms,
                );
            if holds {
                if self.epoch()? != epoch {
                    return Err(ErrorCode::StaleWindow);
                }
                return Ok(OrderStamp {
                    raw_utc_ms: raw,
                    battle_start_utc_ms: after.battle_start_utc_ms,
                    epoch,
                    schedule_revision: after.revision,
                });
            }
            before = after;
        }
        Err(ErrorCode::StaleEpoch)
    }
}

pub fn init(app: &AppHandle) -> HostResult<()> {
    if app.manage(Tracker::default()) {
        Ok(())
    } else {
        Err(ErrorCode::Internal)
    }
}

/// For `windows`: the tracker window was created as this incarnation, the
/// number its page gets from `window_ready`.
pub fn opened(app: &AppHandle, incarnation: u64) -> HostResult<()> {
    tracker(app)?.open(incarnation);
    Ok(())
}

/// For `windows`: this incarnation was closed.
pub fn closed(app: &AppHandle, incarnation: u64) -> HostResult<()> {
    tracker(app)?.close(incarnation);
    Ok(())
}

fn tracker(app: &AppHandle) -> HostResult<tauri::State<'_, Tracker>> {
    app.try_state().ok_or(ErrorCode::NotReady)
}

pub fn context(app: &AppHandle, incarnation: u64) -> HostResult<OrdersContext> {
    let tracker = tracker(app)?;
    tracker.page_started(incarnation)?;
    let kept_match = tracker.kept_match(incarnation)?;
    let stored = settings::stored(app)?.order_tracker;
    Ok(OrdersContext {
        prefs: migration::order_prefs(&stored.unwrap_or(Value::Null)),
        kept_match,
    })
}

pub fn keep_match(
    app: &AppHandle,
    incarnation: u64,
    seq: u64,
    text: Option<String>,
) -> HostResult<()> {
    tracker(app)?.keep_match(incarnation, seq, text)
}

/// The raw clock and its battle, captured together.
pub fn stamp(app: &AppHandle) -> HostResult<OrderStamp> {
    tracker(app)?.stamp_captured(|| schedule::capture(app))
}

pub fn save_prefs(app: &AppHandle, incarnation: u64, edit: OrderPrefsEdit) -> HostResult<()> {
    save(&*tracker(app)?, &settings::host(app)?, incarnation, edit)
}

/// Accept the edit in memory and wake the background flush worker, returning
/// immediately without waiting for the disk. Closing the window or the app in
/// between loses nothing.
pub fn save(
    tracker: &Tracker,
    host: &Arc<Host>,
    incarnation: u64,
    OrderPrefsEdit { prefs, seq }: OrderPrefsEdit,
) -> HostResult<()> {
    let accept = || host.store().accept_order_prefs(prefs);
    match tracker.take(incarnation, seq, accept)? {
        Some(mine) => host.save_accepted(mine),
        // A newer edit has everything this one had.
        None => Ok(()),
    }
}

/// Open an order's page in the system browser; any other address is refused.
pub fn open_external(_app: &AppHandle, url: &str) -> HostResult<()> {
    let id = order_id(url).ok_or(ErrorCode::InvalidUrl)?;
    platform::open_external(&format!("https://allbdb.com/order_{id}/"))
}

/// The id in `https://allbdb.com/order_<id>/`, the only address the tracker
/// links to. The whole text must be that, with `id > 0`.
pub fn order_id(url: &str) -> Option<u32> {
    let digits = url
        .strip_prefix("https://allbdb.com/order_")?
        .strip_suffix('/')?;
    if !(1..=9).contains(&digits.len())
        || digits.starts_with('0')
        || !digits.bytes().all(|b| b.is_ascii_digit())
    {
        return None;
    }
    digits.parse::<u32>().ok().filter(|id| *id > 0)
}

#[cfg(test)]
mod tests {
    use std::cell::Cell;

    use super::*;

    const START: i64 = 1_782_306_000_000;

    fn battle(revision: u64, start: i64) -> Boundaries {
        Boundaries {
            revision,
            battle_time: "09:00 PM".to_owned(),
            prep_start_utc_ms: start - 180_000,
            battle_start_utc_ms: start,
            battle_end_utc_ms: start + 900_000,
            computed_at_utc_ms: start - 3_600_000,
            tz_label: String::new(),
            tz_iana: String::new(),
            tz_offset_minutes: 0,
            detected_region: String::new(),
        }
    }

    #[test]
    fn a_stamp_pairs_the_clock_with_its_battle() {
        let tracker = Tracker::default();
        let clock = || Ok(START as f64 + 10_250.5);
        let schedule = || Ok(battle(7, START));
        assert_eq!(tracker.stamp(clock, schedule), Err(ErrorCode::StaleWindow));
        tracker.open(3);
        assert_eq!(
            tracker.stamp(clock, schedule),
            Ok(OrderStamp {
                raw_utc_ms: START as f64 + 10_250.5,
                battle_start_utc_ms: START,
                epoch: 3,
                schedule_revision: 7,
            })
        );
    }

    #[test]
    fn a_schedule_that_moves_under_the_clock_is_read_again() {
        let tracker = Tracker::default();
        tracker.open(1);
        let reads = Cell::new(0);
        let next = START + 86_400_000;
        let schedule = || {
            reads.set(reads.get() + 1);
            Ok(if reads.get() == 1 {
                battle(1, START)
            } else {
                battle(2, next)
            })
        };
        let stamp = tracker
            .stamp(
                || Ok((START + 900_001) as f64),
                || {
                    let mut battle = schedule()?;
                    battle.computed_at_utc_ms = START;
                    Ok(battle)
                },
            )
            .expect("settles");
        assert_eq!(
            (stamp.battle_start_utc_ms, stamp.schedule_revision),
            (next, 2)
        );
        assert_eq!(reads.get(), 3);

        // One that never settles is an error, not a pair that does not match.
        let moving = Cell::new(0);
        let result = tracker.stamp(
            || Ok(START as f64),
            || {
                moving.set(moving.get() + 1);
                Ok(battle(moving.get(), START))
            },
        );
        assert_eq!(result, Err(ErrorCode::StaleEpoch));
        // Nor is an instant past the battle paired with it.
        let result = tracker.stamp(|| Ok((START + 900_001) as f64), || Ok(battle(1, START)));
        assert_eq!(result, Err(ErrorCode::StaleEpoch));
    }

    #[test]
    fn a_late_close_does_not_retire_the_replacement() {
        let tracker = Tracker::default();
        tracker.open(1);
        tracker.open(2);
        tracker.close(1);
        assert_eq!(tracker.epoch(), Ok(2));
        tracker.open(1);
        assert_eq!(tracker.epoch(), Ok(2));
        tracker.close(2);
        assert_eq!(tracker.epoch(), Err(ErrorCode::StaleWindow));

        // Replaced while the clock was read.
        tracker.open(4);
        let result = tracker.stamp(
            || {
                tracker.open(5);
                Ok(START as f64)
            },
            || Ok(battle(1, START)),
        );
        assert_eq!(result, Err(ErrorCode::StaleWindow));
    }

    /// The match outlives its window, and whatever a page still sends counts
    /// only while it is the newest page and the newest call.
    #[test]
    fn a_match_is_kept_for_the_next_page_only_from_the_newest() {
        let text = |s: &str| Some(s.to_owned());
        let tracker = Tracker::default();
        tracker.open(1);
        assert_eq!(tracker.kept_match(1), Ok(None));
        tracker.keep_match(1, 2, text("b")).expect("kept");
        tracker.keep_match(1, 1, text("a")).expect("too old");
        tracker.close(1);
        // Sent just before the close, handled after it.
        tracker.keep_match(1, 3, text("c")).expect("kept");

        tracker.open(2);
        assert_eq!(tracker.kept_match(2), Ok(text("c")));
        assert_eq!(
            tracker.keep_match(1, 9, text("old")),
            Err(ErrorCode::StaleWindow)
        );
        // A reload in the same window counts from the start.
        tracker.keep_match(2, 5, text("d")).expect("kept");
        assert_eq!(tracker.kept_match(2), Ok(text("d")));
        let huge = "x".repeat(KEPT_MATCH_MAX + 1);
        assert_eq!(
            tracker.keep_match(2, 1, Some(huge)),
            Err(ErrorCode::InvalidValue)
        );
        tracker.keep_match(2, 1, None).expect("a new match");
        assert_eq!(tracker.kept_match(2), Ok(None));
    }

    #[test]
    fn a_clock_failure_is_passed_on() {
        let tracker = Tracker::default();
        tracker.open(1);
        let schedule = || Ok(battle(1, START));
        assert_eq!(
            tracker.stamp(|| Err(ErrorCode::ClockUnavailable), schedule),
            Err(ErrorCode::ClockUnavailable)
        );
        assert_eq!(
            tracker.stamp(|| Ok(f64::NAN), schedule),
            Err(ErrorCode::ClockUnavailable)
        );
    }

    #[test]
    fn only_an_order_page_opens() {
        assert_eq!(order_id("https://allbdb.com/order_1234/"), Some(1234));
        for bad in [
            "https://allbdb.com/",
            "https://allbdb.com/order_/",
            "https://allbdb.com/order_0/",
            "https://allbdb.com/order_12",
            "https://allbdb.com/order_+12/",
            "https://allbdb.com/order_012/",
            "https://allbdb.com/order_12/?x=1",
            "https://allbdb.com/order_12/../",
            "https://allbdb.com/order_1234567890/",
            "https://allbdb.com/order_99999999999/",
            "https://allbdb.com:443/order_12/",
            "https://user@allbdb.com/order_12/",
            "https://allbdb.com.example.org/order_12/",
            "http://allbdb.com/order_12/",
            "file:///order_12/",
            " https://allbdb.com/order_12/",
            "",
        ] {
            assert_eq!(order_id(bad), None, "{bad}");
        }
    }

    #[test]
    fn a_captured_stamp_checks_incarnation_and_validity() {
        let tracker = Tracker::default();
        assert_eq!(
            tracker.stamp_captured(|| Ok((START * 1_000_000, battle(3, START)))),
            Err(ErrorCode::StaleWindow)
        );
        tracker.open(2);
        assert_eq!(
            tracker.stamp_captured(|| Ok((START * 1_000_000 + 500_000, battle(3, START)))),
            Ok(OrderStamp {
                raw_utc_ms: START as f64 + 0.5,
                battle_start_utc_ms: START,
                epoch: 2,
                schedule_revision: 3,
            })
        );
        assert_eq!(
            tracker.stamp_captured(|| Ok(((START + 900_001) * 1_000_000, battle(3, START)))),
            Err(ErrorCode::StaleEpoch)
        );
        assert_eq!(
            tracker.stamp_captured(|| {
                tracker.open(3);
                Ok((START * 1_000_000, battle(3, START)))
            }),
            Err(ErrorCode::StaleWindow)
        );
    }
}
