//! Pushes to the windows. Each goes to named windows, never broadcast, and in
//! order: any thread may push, so one that lost the race to a newer capture
//! is dropped here instead of undoing it. The numbers travel with the payload
//! for the page to order a push against its bootstrap.

use std::sync::{Mutex, PoisonError};

use serde::Serialize;
use tauri::{AppHandle, Emitter};

use crate::{
    dto::{
        event, Boundaries, ClockChange, ErrorCode, OverlayCoveredState, OverlayFrame, OverlayState,
        PracticeRecords, PracticeRoundState, Role, SettingsPersistence, SettingsPreview,
        SettingsSnapshot, SyncStatus,
    },
    HostResult,
};

#[derive(Clone, Debug)]
pub enum Push {
    ClockChanged(ClockChange),
    SyncStatus(SyncStatus),
    SettingsChanged(SettingsSnapshot),
    BoundariesChanged(Boundaries),
    OverlayStateChanged(OverlayState),
    SettingsPersistence(SettingsPersistence),
    /// The window that edits draws its own preview.
    SettingsPreview(SettingsPreview),
    /// "Custom" in a menu: bring the setup page's timer size into view.
    TimerSizeAsked,
    /// Practice round started/ended: Setup's Nanaho stays quiet during a round.
    PracticeRoundChanged(PracticeRoundState),
    /// Host-owned Practice records updated or recovered from a blocked file.
    PracticeRecordsChanged(PracticeRecords),
    /// Hide/park or restore the floating overlay while a Practice round plays.
    OverlayCoveredChanged(OverlayCoveredState),
    /// Overlay window frame updated after a drag, reset or display change.
    OverlayFrameChanged(OverlayFrame),
}

impl Push {
    pub const fn event(&self) -> &'static str {
        match self {
            Push::ClockChanged(_) => event::CLOCK_CHANGED,
            Push::SyncStatus(_) => event::SYNC_STATUS,
            Push::SettingsChanged(_) => event::SETTINGS_CHANGED,
            Push::BoundariesChanged(_) => event::BOUNDARIES_CHANGED,
            Push::OverlayStateChanged(_) => event::OVERLAY_STATE_CHANGED,
            Push::SettingsPersistence(_) => event::SETTINGS_PERSISTENCE_CHANGED,
            Push::SettingsPreview(_) => event::SETTINGS_PREVIEW,
            Push::TimerSizeAsked => event::TIMER_SIZE_ASKED,
            Push::PracticeRoundChanged(_) => event::PRACTICE_ROUND_CHANGED,
            Push::PracticeRecordsChanged(_) => event::PRACTICE_RECORDS_CHANGED,
            Push::OverlayCoveredChanged(_) => event::OVERLAY_COVERED_CHANGED,
            Push::OverlayFrameChanged(_) => event::OVERLAY_FRAME_CHANGED,
        }
    }

    pub const fn targets(&self) -> &'static [Role] {
        match self {
            Push::SyncStatus(_) | Push::TimerSizeAsked | Push::PracticeRoundChanged(_) => {
                &[Role::Setup]
            }
            Push::PracticeRecordsChanged(_) => &[Role::Practice],
            Push::OverlayStateChanged(_) | Push::SettingsPersistence(_) => {
                &[Role::Setup, Role::Practice]
            }
            Push::SettingsPreview(_)
            | Push::OverlayCoveredChanged(_)
            | Push::OverlayFrameChanged(_) => &[Role::Overlay],
            _ => &Role::ALL,
        }
    }
}

/// The newest publication of each numbered stream.
struct Newest {
    clock: Option<ClockChange>,
    settings: Option<u64>,
    boundaries: Option<u64>,
    overlay: Option<u64>,
    persistence: Option<u64>,
    practice_records: Option<u64>,
    preview: Option<(String, u64)>,
}

static NEWEST: Mutex<Newest> = Mutex::new(Newest::new());

impl Newest {
    const fn new() -> Self {
        Newest {
            clock: None,
            settings: None,
            boundaries: None,
            overlay: None,
            persistence: None,
            practice_records: None,
            preview: None,
        }
    }

    /// Whether `push` is newer than what was sent, noting it if so.
    fn accept(&mut self, push: &Push) -> bool {
        fn rises(newest: &mut Option<u64>, number: u64) -> bool {
            let newer = newest.is_none_or(|newest| number > newest);
            if newer {
                *newest = Some(number);
            }
            newer
        }
        match push {
            // Its three counters rise on their own: older only if none did,
            // and then a mix of two captures still counts as their maximum.
            Push::ClockChanged(next) => {
                let last = self.clock.unwrap_or_default();
                let newer = self.clock.is_none()
                    || next.source_revision > last.source_revision
                    || next.model_revision > last.model_revision
                    || next.calibration_revision > last.calibration_revision;
                if newer {
                    self.clock = Some(ClockChange {
                        source_revision: next.source_revision.max(last.source_revision),
                        model_revision: next.model_revision.max(last.model_revision),
                        calibration_revision: next
                            .calibration_revision
                            .max(last.calibration_revision),
                    });
                }
                newer
            }
            // Unnumbered: a heartbeat or controller-serialized state toggle.
            Push::SyncStatus(_)
            | Push::TimerSizeAsked
            | Push::PracticeRoundChanged(_)
            | Push::OverlayCoveredChanged(_)
            | Push::OverlayFrameChanged(_) => true,
            Push::PracticeRecordsChanged(next) => next
                .revision
                .is_none_or(|rev| rises(&mut self.practice_records, rev)),
            Push::SettingsChanged(next) => rises(&mut self.settings, next.revision),
            Push::BoundariesChanged(next) => rises(&mut self.boundaries, next.revision),
            Push::OverlayStateChanged(next) => rises(&mut self.overlay, next.seq),
            Push::SettingsPersistence(next) => rises(&mut self.persistence, next.revision),
            Push::SettingsPreview(next) => {
                let late = self
                    .preview
                    .as_ref()
                    .is_some_and(|(gesture, seq)| *gesture == next.gesture && next.seq <= *seq);
                if !late {
                    self.preview = Some((next.gesture.clone(), next.seq));
                }
                !late
            }
        }
    }
}

/// Send to every target; a window that is closed simply gets nothing, and a
/// push older than one already sent is dropped.
pub fn push(app: &AppHandle, push: Push) -> HostResult<()> {
    if crate::stopping() {
        return Ok(());
    }
    // Held while sending: the windows see the order the numbers were taken in.
    let mut newest = NEWEST.lock().unwrap_or_else(PoisonError::into_inner);
    if !newest.accept(&push) {
        return Ok(());
    }
    match &push {
        Push::ClockChanged(p) => send(app, &push, p),
        Push::SyncStatus(p) => send(app, &push, p),
        Push::SettingsChanged(p) => send(app, &push, p),
        Push::BoundariesChanged(p) => send(app, &push, p),
        Push::OverlayStateChanged(p) => send(app, &push, p),
        Push::SettingsPersistence(p) => send(app, &push, p),
        Push::SettingsPreview(p) => send(app, &push, p),
        Push::TimerSizeAsked => send(app, &push, &()),
        Push::PracticeRoundChanged(p) => send(app, &push, p),
        Push::PracticeRecordsChanged(p) => send(app, &push, p),
        Push::OverlayCoveredChanged(p) => send(app, &push, p),
        Push::OverlayFrameChanged(p) => send(app, &push, p),
    }
}

fn send<T: Serialize + Clone>(app: &AppHandle, push: &Push, payload: &T) -> HostResult<()> {
    let mut result = Ok(());
    for role in push.targets() {
        if app
            .emit_to(role.label(), push.event(), payload.clone())
            .is_err()
        {
            result = Err(ErrorCode::Internal);
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dto::PreviewValues;

    fn clock(source: u64, model: u64, calibration: u64) -> Push {
        Push::ClockChanged(ClockChange {
            source_revision: source,
            model_revision: model,
            calibration_revision: calibration,
        })
    }

    fn overlay(seq: u64) -> Push {
        Push::OverlayStateChanged(OverlayState {
            seq,
            ..OverlayState::default()
        })
    }

    fn preview(gesture: &str, seq: u64) -> Push {
        Push::SettingsPreview(SettingsPreview {
            gesture: gesture.to_owned(),
            seq,
            values: PreviewValues::default(),
            settings_revision: 0,
        })
    }

    #[test]
    fn a_push_that_lost_the_race_is_dropped() {
        let mut newest = Newest::new();
        assert!(newest.accept(&overlay(0)));
        assert!(newest.accept(&overlay(2)));
        assert!(!newest.accept(&overlay(1)));
        assert!(!newest.accept(&overlay(2)));
        assert!(newest.accept(&overlay(3)));
    }

    #[test]
    fn a_clock_change_counts_when_any_counter_rose() {
        let mut newest = Newest::new();
        assert!(newest.accept(&clock(0, 0, 0)));
        assert!(newest.accept(&clock(1, 1, 0)));
        assert!(newest.accept(&clock(1, 1, 1)));
        assert!(!newest.accept(&clock(1, 1, 1)));
        assert!(!newest.accept(&clock(1, 0, 1)));
        // One counter rose while another was read before its own rise.
        assert!(newest.accept(&clock(1, 2, 0)));
        assert!(!newest.accept(&clock(1, 2, 1)));
    }

    #[test]
    fn previews_are_ordered_within_a_gesture() {
        let mut newest = Newest::new();
        assert!(newest.accept(&preview("a", 1)));
        assert!(newest.accept(&preview("a", 3)));
        assert!(!newest.accept(&preview("a", 2)));
        assert!(newest.accept(&preview("b", 1)));
    }

    #[test]
    fn each_event_goes_to_the_windows_that_draw_it() {
        let unsaved = Push::SettingsPersistence(SettingsPersistence::default());
        let round = Push::PracticeRoundChanged(PracticeRoundState { active: true });
        let records = Push::PracticeRecordsChanged(PracticeRecords::default());
        let covered = Push::OverlayCoveredChanged(OverlayCoveredState { covered: true });
        let every = [
            clock(1, 1, 1),
            overlay(1),
            unsaved,
            preview("a", 1),
            round,
            records,
            covered,
        ];
        let targets: Vec<_> = every.iter().map(|p| (p.event(), p.targets())).collect();
        assert_eq!(
            targets,
            [
                (event::CLOCK_CHANGED, &Role::ALL[..]),
                (
                    event::OVERLAY_STATE_CHANGED,
                    &[Role::Setup, Role::Practice][..]
                ),
                (
                    event::SETTINGS_PERSISTENCE_CHANGED,
                    &[Role::Setup, Role::Practice][..],
                ),
                (event::SETTINGS_PREVIEW, &[Role::Overlay][..]),
                (event::PRACTICE_ROUND_CHANGED, &[Role::Setup][..]),
                (event::PRACTICE_RECORDS_CHANGED, &[Role::Practice][..]),
                (event::OVERLAY_COVERED_CHANGED, &[Role::Overlay][..]),
            ]
        );
    }
}
