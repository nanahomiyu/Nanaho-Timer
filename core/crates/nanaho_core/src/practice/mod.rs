//! Battle practice (`docs/core-contracts.md` section 14): the called-seconds
//! game every host plays identically. Sans-IO and integer-only: the host owns
//! the clock and the screen, and feeds the session two things, elapsed ms on
//! the TRUE synced clock since the round started (`poll`) and card taps with
//! their input-event instant (`tap`). The core decides the card stream, the
//! ring rule, the row cooldown, which second is called and when, the
//! judgement and score, the report and the recommendations.
//!
//! Determinism: a session is a pure
//! function of its config and the tap log (slot, instant). Calls are issued at
//! their scheduled instant and expire at their deadline however late the
//! host polls, so wake jitter never changes a call.

mod distraction;
mod recommend;
mod rng;

pub use distraction::{
    distraction_capacity, distraction_plan, sanitize_distraction, DistractionEvent,
    DISTRACTION_DEFAULT, DISTRACTION_EVENT_LEN, DISTRACTION_FLASH, DISTRACTION_FX, DISTRACTION_LOW,
    DISTRACTION_MAX_MS, DISTRACTION_MEDIUM, DISTRACTION_OFF, DISTRACTION_REAL, DISTRACTION_SHAKE,
    FLASH_DURATION_MS, SHAKE_DURATION_MS,
};
pub use recommend::{
    recommend, RecommendInput, Recommendation, HIGHWAY_APPROACH_MAX_OK_MS,
    HIGHWAY_APPROACH_MIN_OK_MS, HIGHWAY_APPROACH_SUGGESTED_MS, MAX_RECOMMENDATIONS,
    MIN_TAPS_FOR_ADVICE, RECO_CALIBRATION, RECO_CALIBRATION_LIMIT, RECO_HIGHWAY_APPROACH,
    RECO_HIGHWAY_ON, RECO_LEN, RECO_MISSED_CALLS, RECO_MORE_TAPS, RECO_NEXT_DISTRACTION,
    RECO_NO_CHANGE, RECO_ROW_RESTING, RECO_WINDOW_TIGHTER, RECO_WINDOW_WIDER,
};
pub use rng::{Xoshiro128, STREAM_CALLS, STREAM_CARDS, STREAM_DISTRACTION};

use crate::timer::BATTLE_DURATION_MS;

// ---------------------------------------------------------------- constants

/// Cards in the hand (the row).
pub const HAND_SIZE: usize = 5;
/// Card kinds in the stream (each draw is one of these, equally likely).
pub const CARD_KINDS: u32 = 20;
/// Element codes.
pub const ELEMENT_FIRE: i32 = 0;
pub const ELEMENT_WIND: i32 = 1;
pub const ELEMENT_WATER: i32 = 2;
/// "No card used yet" for the last-used element.
pub const ELEMENT_NONE: i32 = -1;
/// Whole-row rest after any card use.
pub const COOLDOWN_MS: i64 = 4_000;
/// A call is judged from this long before its window centre...
pub const EARLY_MS: i64 = 1_000;
/// ...to this long after it (inclusive at both ends).
pub const LATE_MS: i64 = 600;
/// Elapsed instant of the first call.
pub const FIRST_CALL_MS: i64 = 1_500;
/// The called second is 3 + rand(8) seconds behind the current readout.
pub const CALL_LEAD_MIN_S: i64 = 3;
pub const CALL_LEAD_CHOICES: u32 = 8;
/// After a call is judged, the next one comes 400 + rand(1201) ms after its deadline
/// (with cooldown on, extended on wide windows so taps up to `CALL_LATE_COVER_MS`
/// after window end still precede the next call's issue when processed in time order).
pub const CALL_GAP_MIN_MS: i64 = 400;
pub const CALL_GAP_CHOICES: u32 = 1_201;
/// Minimum rested-hand margin before a call's window opens (cooldown on).
pub const CALL_READY_MARGIN_MS: i64 = 750;
/// Late taps up to this far after a call's window closes still precede the next
/// call's issue, so the ready-margin guard covers them on every window width.
pub const CALL_LATE_COVER_MS: i64 = 600;
/// How many seconds the card guarantee may push a call back before giving up.
const CALL_GUARD_STEPS: u32 = 40;
/// The practice clock starts at a random readout between 01:00 and 15:00, in 10 ms steps.
pub const START_MIN_MS: i64 = 60_000;
pub const START_CHOICES: u32 = 84_001;
/// Session length in whole minutes.
pub const MINUTES_MIN: i64 = 1;
pub const MINUTES_MAX: i64 = 15;
pub const MINUTES_DEFAULT: i64 = 3;
/// Target window: the `:CC` it opens at and closes at.
pub const WINDOW_START_DEFAULT_CS: i64 = 90;
pub const WINDOW_END_DEFAULT_CS: i64 = 80;
pub const WINDOW_MIN_MS: i64 = 30;
pub const WINDOW_MAX_MS: i64 = 990;

/// Judgements and their points.
pub const JUDGE_PERFECT: i32 = 0;
pub const JUDGE_GREAT: i32 = 1;
pub const JUDGE_GOOD: i32 = 2;
pub const JUDGE_MISS: i32 = 3;
pub const POINTS_PERFECT: i64 = 300;
pub const POINTS_GREAT: i64 = 200;
pub const POINTS_GOOD: i64 = 50;

/// Why a call result has no tap / was missed.
pub const REASON_TAPPED: i32 = 0;
pub const REASON_NO_TAP: i32 = 1;
/// A card used after the call was given kept the row resting when the window opened.
pub const REASON_ROW_RESTING: i32 = 2;

/// Histogram: 10 ms bins over `-250..250` ms, then the two out-of-range bins.
pub const HIST_BIN_MS: i64 = 10;
pub const HIST_RANGE_MS: i64 = 250;
pub const HIST_BINS: usize = 50;
pub const HIST_BELOW: usize = 50;
pub const HIST_ABOVE: usize = 51;
pub const HIST_LEN: usize = 52;

/// Grades (by accuracy = score / (300 x calls)): S >= 90 %, A >= 80, B >= 65, C >= 50, D.
pub const GRADE_S: i32 = 0;
pub const GRADE_A: i32 = 1;
pub const GRADE_B: i32 = 2;
pub const GRADE_C: i32 = 3;
pub const GRADE_D: i32 = 4;

// ---------------------------------------------------------------- cards

/// Element of card kind `kind` (0-7 wind, 8-15 fire, 16 water: with the effect;
/// 17 fire, 18 wind, 19 water: plain). Shares 40 / 40 / 5 / 15 %.
pub const fn card_element(kind: u8) -> i32 {
    match kind {
        0..=7 | 18 => ELEMENT_WIND,
        8..=15 | 17 => ELEMENT_FIRE,
        16 | 19 => ELEMENT_WATER,
        _ => ELEMENT_NONE,
    }
}

/// Whether card kind `kind` has the element effect (can ever show a ring).
pub const fn card_has_effect(kind: u8) -> bool {
    kind <= 16
}

/// The ring rule: an effect card whose element differs from the last used
/// card's element (no ring before the first use). Plain cards set the last
/// used element but never ring.
pub const fn card_ringed(kind: u8, last_element: i32) -> bool {
    card_has_effect(kind) && last_element != ELEMENT_NONE && card_element(kind) != last_element
}

fn draw_card(rng: &mut Xoshiro128) -> u8 {
    u8::try_from(rng.below(CARD_KINDS)).unwrap_or(0)
}

// ---------------------------------------------------------------- config

/// A sanitized session config.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PracticeConfig {
    pub seed: u32,
    /// 1-15 whole minutes.
    pub minutes: i64,
    /// Whole-row 4 s rest after every use (default on).
    pub cooldown: bool,
    /// Target window as the `:CC` it opens and closes at (counting down).
    pub window_start_cs: i64,
    pub window_end_cs: i64,
}

impl PracticeConfig {
    /// Sanitizes every field: minutes outside 1-15 give 3; a window whose ends
    /// are not both 0-99 or whose width is outside 30-990 ms gives `:90-:80`.
    pub fn new(
        seed: u32,
        minutes: i64,
        cooldown: bool,
        window_start_cs: i64,
        window_end_cs: i64,
    ) -> Self {
        let minutes = if (MINUTES_MIN..=MINUTES_MAX).contains(&minutes) {
            minutes
        } else {
            MINUTES_DEFAULT
        };
        let (window_start_cs, window_end_cs) = sanitize_window(window_start_cs, window_end_cs);
        Self {
            seed,
            minutes,
            cooldown,
            window_start_cs,
            window_end_cs,
        }
    }

    /// Session length in ms.
    pub const fn session_ms(&self) -> i64 {
        self.minutes.saturating_mul(60_000)
    }

    /// Window width `W = ((start - end) mod 100) * 10` ms.
    pub fn window_ms(&self) -> i64 {
        window_width_ms(self.window_start_cs, self.window_end_cs)
    }

    /// Window centre within its second, in remaining-ms terms: `start_ms - W / 2`
    /// where `start_cs == 0` is `1000 ms` (top edge of the called second, so
    /// `:00-:90` for call 56 is `00:57:00` to `00:56:90`, centre `950`;
    /// `:90-:80` is `850`; negative when a non-`:00` window crosses down).
    pub fn window_centre_ms(&self) -> i64 {
        let start_ms = if self.window_start_cs == 0 {
            1_000
        } else {
            self.window_start_cs.saturating_mul(10)
        };
        start_ms.saturating_sub(self.window_ms().div_euclid(2))
    }
}

impl Default for PracticeConfig {
    fn default() -> Self {
        Self::new(
            0,
            MINUTES_DEFAULT,
            true,
            WINDOW_START_DEFAULT_CS,
            WINDOW_END_DEFAULT_CS,
        )
    }
}

fn window_width_ms(start_cs: i64, end_cs: i64) -> i64 {
    start_cs
        .saturating_sub(end_cs)
        .rem_euclid(100)
        .saturating_mul(10)
}

/// Keeps a window whose ends are 0-99 and whose width is 30-990 ms, else `:90-:80`.
pub fn sanitize_window(start_cs: i64, end_cs: i64) -> (i64, i64) {
    let ends_ok = (0..=99).contains(&start_cs) && (0..=99).contains(&end_cs);
    if ends_ok && (WINDOW_MIN_MS..=WINDOW_MAX_MS).contains(&window_width_ms(start_cs, end_cs)) {
        (start_cs, end_cs)
    } else {
        (WINDOW_START_DEFAULT_CS, WINDOW_END_DEFAULT_CS)
    }
}

/// Remaining ms on the practice battle clock at elapsed `e`: the clock starts at
/// `r0`, counts down and rolls from 00:00 to 15:00 (a new battle). Always in
/// `1..=900_000`. Exact over all of i64: both operands are reduced modulo the
/// battle before the subtraction, so nothing saturates (no i128: its division
/// pulls unwinding code into the no_std Android `.so`).
pub fn practice_remaining_ms(r0: i64, elapsed_ms: i64) -> i64 {
    r0.rem_euclid(BATTLE_DURATION_MS)
        .saturating_sub(elapsed_ms.rem_euclid(BATTLE_DURATION_MS))
        .saturating_sub(1)
        .rem_euclid(BATTLE_DURATION_MS)
        .saturating_add(1)
}

/// Elapsed instant at which the practice battle shown at `elapsed_ms` started
/// (BATTLE began; negative for the first one). A host renders the practice timer
/// with battle start `round_start_utc + this` on its usual renderer. Exact, except
/// within one battle of `i64::MIN`, where the true instant is below `i64::MIN` and
/// the result saturates to it.
pub fn practice_battle_start_elapsed(r0: i64, elapsed_ms: i64) -> i64 {
    // R - 900000 is in -899_999..=0, so only the low end can saturate.
    elapsed_ms
        .saturating_add(practice_remaining_ms(r0, elapsed_ms).saturating_sub(BATTLE_DURATION_MS))
}

// ---------------------------------------------------------------- results

/// A called second.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Call {
    /// 0, 1, 2, ... in issue order.
    pub index: i64,
    /// The second as shown, 0-59 (`SS` of the called readout).
    pub label: i64,
    /// Window centre on the practice clock (remaining ms, `1..=900_000`).
    pub centre_remaining_ms: i64,
    /// Window centre in elapsed ms (true clock).
    pub centre_elapsed_ms: i64,
    /// Elapsed instant the call was issued (its scheduled instant).
    pub issued_ms: i64,
}

/// The outcome of one call.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct CallResult {
    pub call: Call,
    /// `REASON_TAPPED`, `REASON_NO_TAP` or `REASON_ROW_RESTING`.
    pub reason: i32,
    /// Tap minus window centre in ms (positive = late); 0 without a tap.
    pub offset_ms: i64,
    pub judgement: i32,
    pub points: i64,
    /// Inside the window.
    pub hit: bool,
    /// The tapped card was ringed (reported, never scored).
    pub ringed: bool,
    /// In-window hits in a row once this call closed (spec 14.9).
    pub streak: i64,
}

/// One card use.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct CardUse {
    pub slot: usize,
    pub kind: u8,
    pub ringed: bool,
    /// The new card, entering at the right end (slot 4) after the gap closes.
    pub drawn: u8,
    /// Elapsed instant the row is usable again (`None` with the cooldown off).
    pub unlock_ms: Option<i64>,
}

/// What `poll` found.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PollEvent {
    /// Nothing due; poll again at `next_wake_ms` (elapsed).
    Idle { next_wake_ms: i64 },
    /// A second was called.
    CallIssued(Call),
    /// A call passed its deadline without a tap (a MISS).
    CallExpired(CallResult),
    /// No further call fits in the session.
    Finished,
}

/// What a tap did.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TapEvent {
    /// A card used inside a call's judgement range.
    Judged(CardUse, CallResult),
    /// A card used with no call in range (counted, not scored).
    Stray(CardUse),
    /// The row is resting: nothing happens (no judgement, no cooldown reset).
    Locked,
    /// `poll` has due events up to this instant: drain them, then tap again.
    Behind,
    /// The session finished.
    Ended,
    /// Slot outside 0-4.
    BadSlot,
    /// Elapsed instant before the round started (the countdown).
    NotStarted,
}

/// Running totals (everything the report and the recommendations need).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PracticeTotals {
    pub calls: i64,
    /// Timed taps: calls judged by a tap inside the histogram range
    /// (`-250 <= offset < 250`). They alone feed `sum_ms` / `sum_sq_ms`, the mean,
    /// the spread and the recommendations; a judged tap outside the range is far
    /// off ([`PracticeTotals::far_off`]).
    pub taps: i64,
    pub sum_ms: i64,
    pub sum_sq_ms: i64,
    pub hits: i64,
    pub score: i64,
    pub perfect: i64,
    pub great: i64,
    pub good: i64,
    pub miss: i64,
    pub no_tap: i64,
    pub row_resting: i64,
    pub strays: i64,
    pub window_ms: i64,
    pub histogram: [u16; HIST_LEN],
}

impl PracticeTotals {
    /// Calls judged by a tap more than the histogram range off (`offset < -250`
    /// or `offset >= 250`): scored and judged like any tap, left out of the timing
    /// figures. Not a stored slot: every call ends tapped, unanswered or row
    /// resting, so it is `calls - taps - no_tap - row_resting` (0 for a report
    /// stored before the rule, whose `taps` counted every judged tap).
    pub fn far_off(&self) -> i64 {
        self.calls
            .saturating_sub(self.taps)
            .saturating_sub(self.no_tap)
            .saturating_sub(self.row_resting)
            .max(0)
    }
}

// ---------------------------------------------------------------- session

/// One practice round. Plain data, no allocation; every method is O(1).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PracticeSession {
    config: PracticeConfig,
    cards: Xoshiro128,
    calls: Xoshiro128,
    r0: i64,
    hand: [u8; HAND_SIZE],
    last_element: i32,
    last_tap: Option<i64>,
    now: i64,
    call: Option<Call>,
    issued: i64,
    next_issue: i64,
    done: bool,
    streak: i64,
    totals: PracticeTotals,
}

impl PracticeSession {
    /// Starts a round: draws the clock start (stream 2) and the hand (stream 1).
    pub fn new(config: PracticeConfig) -> Self {
        let mut cards = Xoshiro128::new(config.seed, STREAM_CARDS);
        let mut calls = Xoshiro128::new(config.seed, STREAM_CALLS);
        let r0 =
            START_MIN_MS.saturating_add(i64::from(calls.below(START_CHOICES)).saturating_mul(10));
        let mut hand = [0u8; HAND_SIZE];
        for card in &mut hand {
            *card = draw_card(&mut cards);
        }
        Self {
            config,
            cards,
            calls,
            r0,
            hand,
            last_element: ELEMENT_NONE,
            last_tap: None,
            now: 0,
            call: None,
            issued: 0,
            next_issue: FIRST_CALL_MS,
            done: false,
            streak: 0,
            totals: PracticeTotals {
                calls: 0,
                taps: 0,
                sum_ms: 0,
                sum_sq_ms: 0,
                hits: 0,
                score: 0,
                perfect: 0,
                great: 0,
                good: 0,
                miss: 0,
                no_tap: 0,
                row_resting: 0,
                strays: 0,
                window_ms: config.window_ms(),
                histogram: [0; HIST_LEN],
            },
        }
    }

    pub const fn config(&self) -> &PracticeConfig {
        &self.config
    }

    /// The practice clock's start readout (remaining ms at elapsed 0).
    pub const fn r0(&self) -> i64 {
        self.r0
    }

    pub const fn hand(&self) -> [u8; HAND_SIZE] {
        self.hand
    }

    /// Element of the last used card, `ELEMENT_NONE` before the first use.
    pub const fn last_element(&self) -> i32 {
        self.last_element
    }

    /// Whether the card in `slot` shows a ring now.
    pub fn ringed(&self, slot: usize) -> bool {
        self.hand
            .get(slot)
            .is_some_and(|&kind| card_ringed(kind, self.last_element))
    }

    /// Elapsed instant the row is usable again (`None`: never used, or cooldown off).
    pub fn unlock_ms(&self) -> Option<i64> {
        if !self.config.cooldown {
            return None;
        }
        self.last_tap.map(|t| t.saturating_add(COOLDOWN_MS))
    }

    /// Whether the row rests at elapsed `e`.
    pub fn locked_at(&self, elapsed_ms: i64) -> bool {
        self.unlock_ms().is_some_and(|u| elapsed_ms < u)
    }

    /// The open call, if any.
    pub const fn call(&self) -> Option<Call> {
        self.call
    }

    /// No call is open and none will be issued.
    pub const fn finished(&self) -> bool {
        self.done && self.call.is_none()
    }

    pub const fn totals(&self) -> &PracticeTotals {
        &self.totals
    }

    /// In-window hits in a row (spec 14.9): a call judged inside the window adds
    /// one, any other closed call (judged outside it, or expired for any reason)
    /// resets it, a stray or a resting tap leaves it.
    pub const fn streak(&self) -> i64 {
        self.streak
    }

    /// Remaining ms on the practice clock at elapsed `e`.
    pub fn remaining_ms(&self, elapsed_ms: i64) -> i64 {
        practice_remaining_ms(self.r0, elapsed_ms)
    }

    /// Whether `poll(e)` has something due (a deadline passed or a call is scheduled).
    fn due(&self, e: i64) -> bool {
        match self.call {
            Some(c) => e > c.centre_elapsed_ms.saturating_add(LATE_MS),
            None => !self.done && e >= self.next_issue,
        }
    }

    /// Advances the schedule to elapsed `e` (true clock), one event per call:
    /// the host loops until `Idle` or `Finished`. An instant earlier than one
    /// already processed counts as that instant (time never runs back).
    pub fn poll(&mut self, elapsed_ms: i64) -> PollEvent {
        let e = elapsed_ms.max(self.now);
        self.now = e;
        if let Some(c) = self.call {
            let deadline = c.centre_elapsed_ms.saturating_add(LATE_MS);
            if e <= deadline {
                return PollEvent::Idle {
                    next_wake_ms: deadline.saturating_add(1),
                };
            }
            let row_resting = self.config.cooldown
                && self.last_tap.is_some_and(|t| {
                    // A tap made just before the issue but delivered after it
                    // is moved to the issue instant: it rests the row too.
                    t >= c.issued_ms
                        && t.saturating_add(COOLDOWN_MS)
                            > c.centre_elapsed_ms
                                .saturating_sub(self.totals.window_ms.div_euclid(2))
                });
            let mut result = CallResult {
                call: c,
                reason: if row_resting {
                    REASON_ROW_RESTING
                } else {
                    REASON_NO_TAP
                },
                offset_ms: 0,
                judgement: JUDGE_MISS,
                points: 0,
                hit: false,
                ringed: false,
                streak: 0,
            };
            self.record(&mut result);
            self.schedule_next(c);
            return PollEvent::CallExpired(result);
        }
        if self.done {
            return PollEvent::Finished;
        }
        if e < self.next_issue {
            return PollEvent::Idle {
                next_wake_ms: self.next_issue,
            };
        }
        match self.issue(self.next_issue) {
            Some(c) => PollEvent::CallIssued(c),
            None => PollEvent::Finished,
        }
    }

    /// Issues the call scheduled at elapsed `t`: the second `3 + rand(8)` behind
    /// the readout at `t`, pushed one second later while the row would still rest
    /// or leave less than `CALL_READY_MARGIN_MS` before its window opens; none
    /// (session over) when its deadline would pass the session end.
    fn issue(&mut self, t: i64) -> Option<Call> {
        let remaining = self.remaining_ms(t);
        let lead = CALL_LEAD_MIN_S.saturating_add(i64::from(self.calls.below(CALL_LEAD_CHOICES)));
        let mut second = remaining.div_euclid(1_000).saturating_sub(lead);
        let off = self.config.window_centre_ms();
        let half = self.totals.window_ms.div_euclid(2);
        let unlock = self.unlock_ms();
        for _ in 0..CALL_GUARD_STEPS {
            let rc = second.saturating_mul(1_000).saturating_add(off);
            let ec = t.saturating_add(remaining.saturating_sub(rc).rem_euclid(BATTLE_DURATION_MS));
            if unlock
                .is_some_and(|u| ec.saturating_sub(half) < u.saturating_add(CALL_READY_MARGIN_MS))
            {
                second = second.saturating_sub(1);
                continue;
            }
            if ec.saturating_add(LATE_MS) > self.config.session_ms() {
                break;
            }
            let call = Call {
                index: self.issued,
                label: second.rem_euclid(60),
                centre_remaining_ms: rc
                    .saturating_sub(1)
                    .rem_euclid(BATTLE_DURATION_MS)
                    .saturating_add(1),
                centre_elapsed_ms: ec,
                issued_ms: t,
            };
            self.issued = self.issued.saturating_add(1);
            self.call = Some(call);
            return Some(call);
        }
        self.done = true;
        None
    }

    /// Marks the round done when even the nearest possible call from
    /// `self.next_issue` and the current `unlock` would end past the session:
    /// the readout on a whole second and the smallest lead put its centre
    /// `3000 - c` ms after the issue instant, and with cooldown on any known
    /// `unlock` puts its centre at least `unlock + CALL_READY_MARGIN_MS + W / 2`
    /// (conservative: ignores the whole-second grid, so a round may still wait
    /// until the next issue poll, up to about 2.2 s, when only the grid rules
    /// out the last call). Called
    /// after every closed call and after any later stray tap updates `unlock`.
    fn finish_if_no_call_fits(&mut self) {
        if self.call.is_some() || self.done {
            return;
        }
        let half = self.totals.window_ms.div_euclid(2);
        let lead_deadline = self
            .next_issue
            .saturating_add(CALL_LEAD_MIN_S.saturating_mul(1_000))
            .saturating_sub(self.config.window_centre_ms())
            .saturating_add(LATE_MS);
        let ready_deadline = self.unlock_ms().map_or(i64::MIN, |u| {
            u.saturating_add(CALL_READY_MARGIN_MS)
                .saturating_add(half)
                .saturating_add(LATE_MS)
        });
        if lead_deadline.max(ready_deadline) > self.config.session_ms() {
            self.done = true;
        }
    }

    /// Schedules the next call after `c`, or finishes the round at once when no
    /// further call can fit in the session.
    fn schedule_next(&mut self, c: Call) {
        let gap = CALL_GAP_MIN_MS.saturating_add(i64::from(self.calls.below(CALL_GAP_CHOICES)));
        let half = self.totals.window_ms.div_euclid(2);
        let after = if self.config.cooldown {
            LATE_MS.max(
                half.saturating_add(CALL_LATE_COVER_MS)
                    .saturating_add(1)
                    .saturating_sub(CALL_GAP_MIN_MS),
            )
        } else {
            LATE_MS
        };
        self.next_issue = c
            .centre_elapsed_ms
            .saturating_add(after)
            .saturating_add(gap);
        self.call = None;
        self.finish_if_no_call_fits();
    }

    /// A tap on hand slot `slot` at elapsed `e` (the input event's instant on the
    /// true clock). The used card leaves, the cards to its right close the gap
    /// and the next draw enters at slot 4; the row rests 4 s (cooldown on).
    /// Judged when a call is open and `e` is within `[centre - 1000, centre + 600]`.
    pub fn tap(&mut self, slot: usize, elapsed_ms: i64) -> TapEvent {
        if elapsed_ms < 0 {
            return TapEvent::NotStarted;
        }
        let e = elapsed_ms.max(self.now);
        if self.due(e) {
            return TapEvent::Behind;
        }
        // Every result past this point (Ended, BadSlot, Locked, a card use) moves
        // the processed instant, so no later tap can be judged before it.
        self.now = e;
        if self.finished() {
            return TapEvent::Ended;
        }
        let Some(&kind) = self.hand.get(slot) else {
            return TapEvent::BadSlot;
        };
        if self.locked_at(e) {
            return TapEvent::Locked;
        }
        let ringed = card_ringed(kind, self.last_element);
        self.last_element = card_element(kind);
        // Close the gap, then the new draw enters at the right end.
        let mut i = slot;
        while let Some(next) = self.hand.get(i.saturating_add(1)).copied() {
            if let Some(cur) = self.hand.get_mut(i) {
                *cur = next;
            }
            i = i.saturating_add(1);
        }
        let drawn = draw_card(&mut self.cards);
        if let Some(last) = self.hand.last_mut() {
            *last = drawn;
        }
        self.last_tap = Some(e);
        let used = CardUse {
            slot,
            kind,
            ringed,
            drawn,
            unlock_ms: self.unlock_ms(),
        };
        if let Some(c) = self.call {
            let centre = c.centre_elapsed_ms;
            if e >= centre.saturating_sub(EARLY_MS) && e <= centre.saturating_add(LATE_MS) {
                let offset = e.saturating_sub(centre);
                let (judgement, points, hit) = judge(self.totals.window_ms, offset);
                let mut result = CallResult {
                    call: c,
                    reason: REASON_TAPPED,
                    offset_ms: offset,
                    judgement,
                    points,
                    hit,
                    ringed,
                    streak: 0,
                };
                self.record(&mut result);
                self.schedule_next(c);
                return TapEvent::Judged(used, result);
            }
        }
        self.totals.strays = self.totals.strays.saturating_add(1);
        self.finish_if_no_call_fits();
        TapEvent::Stray(used)
    }

    /// Counts a closed call and stamps the streak it leaves on `r`.
    fn record(&mut self, r: &mut CallResult) {
        self.streak = if r.hit {
            self.streak.saturating_add(1)
        } else {
            0
        };
        r.streak = self.streak;
        let t = &mut self.totals;
        t.calls = t.calls.saturating_add(1);
        t.score = t.score.saturating_add(r.points);
        if r.hit {
            t.hits = t.hits.saturating_add(1);
        }
        let count = match r.judgement {
            JUDGE_PERFECT => &mut t.perfect,
            JUDGE_GREAT => &mut t.great,
            JUDGE_GOOD => &mut t.good,
            _ => &mut t.miss,
        };
        *count = count.saturating_add(1);
        match r.reason {
            REASON_TAPPED => {
                let bin = hist_bin(r.offset_ms);
                if let Some(count) = t.histogram.get_mut(bin) {
                    *count = count.saturating_add(1);
                }
                // A tap past the histogram range (a misread second) is far off:
                // counted by the histogram's edge bin, left out of every timing
                // figure (spec 14.5).
                if bin < HIST_BINS {
                    t.taps = t.taps.saturating_add(1);
                    t.sum_ms = t.sum_ms.saturating_add(r.offset_ms);
                    t.sum_sq_ms = t
                        .sum_sq_ms
                        .saturating_add(r.offset_ms.saturating_mul(r.offset_ms));
                }
            }
            REASON_ROW_RESTING => t.row_resting = t.row_resting.saturating_add(1),
            _ => t.no_tap = t.no_tap.saturating_add(1),
        }
    }

    /// The report so far (final once `finished`, or when the user ends early: an
    /// open call is not counted).
    pub fn report(&self) -> PracticeReport {
        PracticeReport::from_totals(&self.totals)
    }
}

/// Judgement of a tap `offset` ms from the centre of a `w` ms window: inside the
/// half-open window `-w/2 <= off < w/2` it is PERFECT when `|off| <= w/4`, else
/// GREAT; outside it GOOD when `|off| <= w`, else MISS.
pub fn judge(window_ms: i64, offset_ms: i64) -> (i32, i64, bool) {
    let a = offset_ms.saturating_abs();
    let twice = offset_ms.saturating_mul(2);
    let in_window = twice >= window_ms.saturating_neg() && twice < window_ms;
    if in_window && a.saturating_mul(4) <= window_ms {
        (JUDGE_PERFECT, POINTS_PERFECT, true)
    } else if in_window {
        (JUDGE_GREAT, POINTS_GREAT, true)
    } else if a <= window_ms {
        (JUDGE_GOOD, POINTS_GOOD, false)
    } else {
        (JUDGE_MISS, 0, false)
    }
}

/// Histogram bin of an offset: `(off + 250) / 10` inside `-250..250`, else
/// `HIST_BELOW` / `HIST_ABOVE`.
pub fn hist_bin(offset_ms: i64) -> usize {
    if offset_ms < HIST_RANGE_MS.saturating_neg() {
        HIST_BELOW
    } else if offset_ms >= HIST_RANGE_MS {
        HIST_ABOVE
    } else {
        usize::try_from(
            offset_ms
                .saturating_add(HIST_RANGE_MS)
                .div_euclid(HIST_BIN_MS),
        )
        .unwrap_or(HIST_BELOW)
    }
}

// ---------------------------------------------------------------- report

/// Report figures, all integers (hosts format them).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PracticeReport {
    pub totals: PracticeTotals,
    /// 300 x calls.
    pub max_score: i64,
    /// score / max_score in permille, rounded half up.
    pub accuracy_permille: i64,
    /// hits / calls in permille, rounded half up.
    pub hit_rate_permille: i64,
    /// Mean offset of the timed taps x 100, rounded half away from zero.
    pub mean_x100: i64,
    /// Sample SD x 100, floored (0 below two taps).
    pub sd_x100: i64,
    /// Standard error (SD / sqrt(taps)) x 100, floored.
    pub se_x100: i64,
    pub grade: i32,
}

impl PracticeReport {
    pub fn from_totals(t: &PracticeTotals) -> Self {
        let max_score = t.calls.saturating_mul(POINTS_PERFECT);
        let accuracy_permille = div_round(t.score.saturating_mul(1_000), max_score);
        let hit_rate_permille = div_round(t.hits.saturating_mul(1_000), t.calls);
        let mean_x100 = div_round(t.sum_ms.saturating_mul(100), t.taps);
        let spread = Spread::of(t);
        let sd_x100 = spread.map_or(0, |s| {
            isqrt(s.dev.saturating_mul(10_000).checked_div(s.den).unwrap_or(0))
        });
        let se_x100 = spread.map_or(0, |s| {
            isqrt(
                s.dev
                    .saturating_mul(10_000)
                    .checked_div(s.den.saturating_mul(t.taps))
                    .unwrap_or(0),
            )
        });
        let ten = t.score.saturating_mul(10);
        let grade = if ten >= max_score.saturating_mul(9) {
            GRADE_S
        } else if ten >= max_score.saturating_mul(8) {
            GRADE_A
        } else if t.score.saturating_mul(100) >= max_score.saturating_mul(65) {
            GRADE_B
        } else if t.score.saturating_mul(2) >= max_score {
            GRADE_C
        } else {
            GRADE_D
        };
        Self {
            totals: *t,
            max_score,
            accuracy_permille,
            hit_rate_permille,
            mean_x100,
            sd_x100,
            se_x100,
            grade: if t.calls == 0 { GRADE_D } else { grade },
        }
    }
}

/// `n * sum_sq - sum^2` (n^2 times the population variance) and `n (n - 1)`:
/// the sample variance is `dev / den`. `None` below two taps.
#[derive(Clone, Copy)]
pub(crate) struct Spread {
    pub dev: i64,
    pub den: i64,
}

impl Spread {
    pub(crate) fn of(t: &PracticeTotals) -> Option<Self> {
        let n = t.taps;
        if n < 2 {
            return None;
        }
        let dev = n
            .checked_mul(t.sum_sq_ms)?
            .checked_sub(t.sum_ms.checked_mul(t.sum_ms)?)?
            .max(0);
        let den = n.checked_mul(n.checked_sub(1)?)?;
        Some(Self { dev, den })
    }
}

/// `a / b` rounded half away from zero; 0 when `b <= 0`.
pub(crate) fn div_round(a: i64, b: i64) -> i64 {
    if b <= 0 {
        return 0;
    }
    let (Some(q), Some(r)) = (a.checked_div(b), a.checked_rem(b)) else {
        return 0;
    };
    if r.saturating_abs().saturating_mul(2) >= b {
        if a < 0 {
            q.saturating_sub(1)
        } else {
            q.saturating_add(1)
        }
    } else {
        q
    }
}

/// Floor of the square root (0 for negative input), integer only.
pub(crate) fn isqrt(v: i64) -> i64 {
    let Ok(v) = u64::try_from(v) else {
        return 0;
    };
    // Bit-by-bit method: exact for every u64.
    let mut rem = v;
    let mut root: u64 = 0;
    let mut bit: u64 = 1 << 62;
    while bit > rem {
        bit >>= 2;
    }
    while bit != 0 {
        let trial = root.saturating_add(bit);
        if rem >= trial {
            rem = rem.saturating_sub(trial);
            root = (root >> 1).saturating_add(bit);
        } else {
            root >>= 1;
        }
        bit >>= 2;
    }
    i64::try_from(root).unwrap_or(i64::MAX)
}

// ---------------------------------------------------------------- flat records

/// Event record slots (every binding exchanges events as `i64[EVENT_LEN]`).
pub const EV_KIND: usize = 0;
/// Idle: next wake. Card use: unlock instant (-1: none).
pub const EV_WAKE: usize = 1;
pub const EV_CALL_INDEX: usize = 2;
pub const EV_LABEL: usize = 3;
pub const EV_CENTRE_REMAINING: usize = 4;
pub const EV_CENTRE_ELAPSED: usize = 5;
pub const EV_ISSUED: usize = 6;
pub const EV_REASON: usize = 7;
pub const EV_OFFSET: usize = 8;
pub const EV_JUDGEMENT: usize = 9;
pub const EV_POINTS: usize = 10;
pub const EV_HIT: usize = 11;
pub const EV_SLOT: usize = 12;
pub const EV_CARD: usize = 13;
pub const EV_DRAWN: usize = 14;
pub const EV_RINGED: usize = 15;
/// The streak after a closed call (expired, judged); -1 on every other kind.
pub const EV_STREAK: usize = 16;
pub const EVENT_LEN: usize = 17;

/// Event kinds (`EV_KIND`).
pub const EVENT_IDLE: i64 = 0;
pub const EVENT_CALL: i64 = 1;
pub const EVENT_EXPIRED: i64 = 2;
pub const EVENT_FINISHED: i64 = 3;
pub const EVENT_JUDGED: i64 = 4;
pub const EVENT_STRAY: i64 = 5;
pub const EVENT_LOCKED: i64 = 6;
pub const EVENT_BEHIND: i64 = 7;
pub const EVENT_ENDED: i64 = 8;
pub const EVENT_BAD_SLOT: i64 = 9;
pub const EVENT_NOT_STARTED: i64 = 10;

fn put(out: &mut [i64; EVENT_LEN], slot: usize, value: i64) {
    if let Some(v) = out.get_mut(slot) {
        *v = value;
    }
}

fn put_call(out: &mut [i64; EVENT_LEN], c: &Call) {
    put(out, EV_CALL_INDEX, c.index);
    put(out, EV_LABEL, c.label);
    put(out, EV_CENTRE_REMAINING, c.centre_remaining_ms);
    put(out, EV_CENTRE_ELAPSED, c.centre_elapsed_ms);
    put(out, EV_ISSUED, c.issued_ms);
}

fn put_result(out: &mut [i64; EVENT_LEN], r: &CallResult) {
    put_call(out, &r.call);
    put(out, EV_REASON, i64::from(r.reason));
    put(out, EV_OFFSET, r.offset_ms);
    put(out, EV_JUDGEMENT, i64::from(r.judgement));
    put(out, EV_POINTS, r.points);
    put(out, EV_HIT, i64::from(r.hit));
    put(out, EV_STREAK, r.streak);
}

fn put_use(out: &mut [i64; EVENT_LEN], u: &CardUse) {
    put(out, EV_WAKE, u.unlock_ms.unwrap_or(-1));
    put(out, EV_SLOT, i64::try_from(u.slot).unwrap_or(-1));
    put(out, EV_CARD, i64::from(u.kind));
    put(out, EV_DRAWN, i64::from(u.drawn));
    put(out, EV_RINGED, i64::from(u.ringed));
}

/// Unused slots are -1 (fields that do not apply to the kind).
const EMPTY_EVENT: [i64; EVENT_LEN] = [-1; EVENT_LEN];

impl PollEvent {
    pub fn to_slots(&self) -> [i64; EVENT_LEN] {
        let mut out = EMPTY_EVENT;
        match self {
            Self::Idle { next_wake_ms } => {
                put(&mut out, EV_KIND, EVENT_IDLE);
                put(&mut out, EV_WAKE, *next_wake_ms);
            }
            Self::CallIssued(c) => {
                put(&mut out, EV_KIND, EVENT_CALL);
                put_call(&mut out, c);
            }
            Self::CallExpired(r) => {
                put(&mut out, EV_KIND, EVENT_EXPIRED);
                put_result(&mut out, r);
            }
            Self::Finished => put(&mut out, EV_KIND, EVENT_FINISHED),
        }
        out
    }
}

impl TapEvent {
    pub fn to_slots(&self) -> [i64; EVENT_LEN] {
        let mut out = EMPTY_EVENT;
        let kind = match self {
            Self::Judged(u, r) => {
                put_result(&mut out, r);
                put_use(&mut out, u);
                EVENT_JUDGED
            }
            Self::Stray(u) => {
                put_use(&mut out, u);
                EVENT_STRAY
            }
            Self::Locked => EVENT_LOCKED,
            Self::Behind => EVENT_BEHIND,
            Self::Ended => EVENT_ENDED,
            Self::BadSlot => EVENT_BAD_SLOT,
            Self::NotStarted => EVENT_NOT_STARTED,
        };
        put(&mut out, EV_KIND, kind);
        out
    }
}

/// Session state slots (`PracticeSession::state_slots`).
pub const ST_R0: usize = 0;
pub const ST_LAST_ELEMENT: usize = 1;
/// Unlock instant, -1 when none.
pub const ST_UNLOCK: usize = 2;
pub const ST_FINISHED: usize = 3;
/// Calls issued so far.
pub const ST_ISSUED: usize = 4;
/// 1 while a call is open.
pub const ST_CALL_OPEN: usize = 5;
/// Five card kinds, then five ring flags.
pub const ST_HAND: usize = 6;
pub const ST_RINGS: usize = 11;
pub const STATE_LEN: usize = 16;

impl PracticeSession {
    pub fn state_slots(&self) -> [i64; STATE_LEN] {
        let mut out = [0i64; STATE_LEN];
        let mut set = |slot: usize, v: i64| {
            if let Some(o) = out.get_mut(slot) {
                *o = v;
            }
        };
        set(ST_R0, self.r0);
        set(ST_LAST_ELEMENT, i64::from(self.last_element));
        set(ST_UNLOCK, self.unlock_ms().unwrap_or(-1));
        set(ST_FINISHED, i64::from(self.finished()));
        set(ST_ISSUED, self.issued);
        set(ST_CALL_OPEN, i64::from(self.call.is_some()));
        for (i, &kind) in self.hand.iter().enumerate() {
            set(ST_HAND.saturating_add(i), i64::from(kind));
            set(
                ST_RINGS.saturating_add(i),
                i64::from(card_ringed(kind, self.last_element)),
            );
        }
        out
    }
}

/// Report slots (`PracticeReport::to_slots`); the histogram travels separately.
pub const RP_CALLS: usize = 0;
pub const RP_TAPS: usize = 1;
pub const RP_HITS: usize = 2;
pub const RP_SCORE: usize = 3;
pub const RP_MAX_SCORE: usize = 4;
pub const RP_ACCURACY_PERMILLE: usize = 5;
pub const RP_HIT_RATE_PERMILLE: usize = 6;
pub const RP_MEAN_X100: usize = 7;
pub const RP_SD_X100: usize = 8;
pub const RP_SE_X100: usize = 9;
pub const RP_GRADE: usize = 10;
pub const RP_PERFECT: usize = 11;
pub const RP_GREAT: usize = 12;
pub const RP_GOOD: usize = 13;
pub const RP_MISS: usize = 14;
pub const RP_NO_TAP: usize = 15;
pub const RP_ROW_RESTING: usize = 16;
pub const RP_STRAYS: usize = 17;
pub const RP_SUM_MS: usize = 18;
pub const RP_SUM_SQ_MS: usize = 19;
pub const RP_WINDOW_MS: usize = 20;
pub const REPORT_LEN: usize = 21;

impl PracticeReport {
    pub fn to_slots(&self) -> [i64; REPORT_LEN] {
        let t = &self.totals;
        [
            t.calls,
            t.taps,
            t.hits,
            t.score,
            self.max_score,
            self.accuracy_permille,
            self.hit_rate_permille,
            self.mean_x100,
            self.sd_x100,
            self.se_x100,
            i64::from(self.grade),
            t.perfect,
            t.great,
            t.good,
            t.miss,
            t.no_tap,
            t.row_resting,
            t.strays,
            t.sum_ms,
            t.sum_sq_ms,
            t.window_ms,
        ]
    }

    /// Rebuilds the totals the recommendations read from report slots (a stored
    /// history entry, or a host's synthetic case); the histogram is not needed.
    pub fn totals_from_slots(slots: &[i64]) -> PracticeTotals {
        let g = |i: usize| slots.get(i).copied().unwrap_or(0);
        PracticeTotals {
            calls: g(RP_CALLS),
            taps: g(RP_TAPS),
            sum_ms: g(RP_SUM_MS),
            sum_sq_ms: g(RP_SUM_SQ_MS),
            hits: g(RP_HITS),
            score: g(RP_SCORE),
            perfect: g(RP_PERFECT),
            great: g(RP_GREAT),
            good: g(RP_GOOD),
            miss: g(RP_MISS),
            no_tap: g(RP_NO_TAP),
            row_resting: g(RP_ROW_RESTING),
            strays: g(RP_STRAYS),
            window_ms: g(RP_WINDOW_MS),
            histogram: [0; HIST_LEN],
        }
    }
}

// ---------------------------------------------------------------- flat helpers for the bindings

/// Sanitized config fields: `[minutes, window_start_cs, window_end_cs, window_ms, window_centre_ms]`.
pub const SANITIZED_LEN: usize = 5;

/// What [`PracticeConfig::new`] keeps of `(minutes, start_cs, end_cs)`, flat.
pub fn sanitize_slots(minutes: i64, start_cs: i64, end_cs: i64) -> [i64; SANITIZED_LEN] {
    let c = PracticeConfig::new(0, minutes, true, start_cs, end_cs);
    [
        c.minutes,
        c.window_start_cs,
        c.window_end_cs,
        c.window_ms(),
        c.window_centre_ms(),
    ]
}

/// [`PracticeTotals::far_off`] over report slots (a fresh or a stored report;
/// missing slots read 0, so a row stored before the rule reads 0). The one
/// definition every host's report screen reads.
pub fn far_off_slots(report: &[i64]) -> i64 {
    PracticeReport::totals_from_slots(report).far_off()
}

/// [`recommend`] over report slots: writes `count * RECO_LEN` values (code, a, b)
/// into `out` and returns `count`.
pub fn recommend_slots(
    report: &[i64],
    input: &RecommendInput,
    out: &mut [i64; MAX_RECOMMENDATIONS * RECO_LEN],
) -> usize {
    let totals = PracticeReport::totals_from_slots(report);
    let (items, count) = recommend(&totals, input);
    *out = [0; MAX_RECOMMENDATIONS * RECO_LEN];
    for (chunk, r) in out.chunks_exact_mut(RECO_LEN).zip(items.iter().take(count)) {
        if let [code, a, b] = chunk {
            *code = i64::from(r.code);
            *a = r.a;
            *b = r.b;
        }
    }
    count
}

/// Layout constants every binding checks at load time, in this order.
pub const CONSTANTS: [i64; 16] = [
    EVENT_LEN as i64,
    STATE_LEN as i64,
    REPORT_LEN as i64,
    HIST_LEN as i64,
    RECO_LEN as i64,
    MAX_RECOMMENDATIONS as i64,
    DISTRACTION_EVENT_LEN as i64,
    HAND_SIZE as i64,
    SANITIZED_LEN as i64,
    COOLDOWN_MS,
    EARLY_MS,
    LATE_MS,
    MINUTES_MIN,
    MINUTES_MAX,
    MINUTES_DEFAULT,
    DISTRACTION_DEFAULT as i64,
];
/// Length of [`CONSTANTS`].
pub const CONSTANT_COUNT: usize = 16;
