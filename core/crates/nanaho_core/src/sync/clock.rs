//! Disciplined clock and sync state (spec 10.4) plus the warm-start cache (10.8).
#![allow(clippy::cast_precision_loss, clippy::cast_possible_truncation)]

use super::filter::Observation;

const NS_PER_MS: f64 = 1e6;
const DRIFT_POINTS: usize = 32;
/// Drift estimate clamp, ppm.
pub const MAX_DRIFT_PPM: f64 = 200.0;
/// Shortest span of monotonic time the bound's rate evidence is measured over
/// (spec 10.4): a closer pair of observations (a Re-sync tap after a round)
/// keeps the older one as the anchor, so network noise over a short span
/// cannot read as drift.
pub const RATE_BASELINE_NS: i64 = 10_000_000_000;
/// Residuals up to this slew; larger ones step.
pub const SLEW_LIMIT_MS: f64 = 50.0;
/// Last good observation older than this reads HOLDOVER.
pub const HOLDOVER_AFTER_MS: f64 = 60_000.0;
/// GREEN ceiling.
pub const GREEN_MS: f64 = 12.0;
/// YELLOW ceiling.
pub const YELLOW_MS: f64 = 25.0;
/// Presentation bound: half a frame at 120 Hz.
pub const PRESENTATION_BOUND_MS: f64 = 1000.0 / 120.0 / 2.0;
/// UI scheduler jitter bound.
pub const SCHEDULER_BOUND_MS: f64 = 0.6;
/// Network bound before any observation.
pub const BOOTSTRAP_NETWORK_BOUND_MS: f64 = 35.0;
/// Warm-start cache freshness.
pub const CACHE_MAX_AGE_MS: i64 = 7 * 24 * 3_600_000;
/// Crystal drift floor inflating a seeded bound and the bound after a resume.
pub const CACHE_DRIFT_FLOOR_PPM: f64 = 50.0;
/// A suspend shorter than this (an app switch, a scheduler hiccup) is not one.
pub const RESUME_MIN_NS: i64 = 1_000_000_000;
/// Maximum span between receive stamps in a [`RoundClock`] round. The filter
/// projects each sample to the latest stamp without correcting for drift.
/// Dropping older samples limits the drift error when a hidden tab is
/// throttled or the host misses a sleep.
pub const ROUND_SPAN_NS: i64 = 10_000_000_000;

/// The resume boundary rule (spec 10.1), the one comparison both the engine
/// and [`RoundClock`] apply: an exchange whose request was stamped at or
/// before the boundary (the largest `at_mono` of every reported resume, on
/// the same monotonic clock as `t1_mono`) is refused. Ties are refused: a
/// coarse clock (a browser's `performance.now()`) can stamp a pre-sleep send
/// and the wake check with the same value, and nothing tells them apart.
pub const fn before_resume(t1_mono: i64, boundary: Option<i64>) -> bool {
    match boundary {
        Some(b) => t1_mono <= b,
        None => false,
    }
}

/// The boundary after a resume noticed at `at_mono`: it only moves forward.
pub const fn raise_boundary(boundary: Option<i64>, at_mono: i64) -> Option<i64> {
    match boundary {
        Some(b) if b >= at_mono => Some(b),
        _ => Some(at_mono),
    }
}

/// Sync state shown on the setup screen.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum State {
    Unsynced = 0,
    Holdover = 1,
    Green = 2,
    Yellow = 3,
    Red = 4,
}

impl State {
    /// The 1.2.x label strings.
    pub const fn name(self) -> &'static str {
        match self {
            State::Unsynced => "UNSYNCED",
            State::Holdover => "HOLDOVER",
            State::Green => "GREEN",
            State::Yellow => "YELLOW",
            State::Red => "RED",
        }
    }
}

/// What the render path needs to turn a monotonic reading into UTC. Small and
/// `Copy`: hosts publish it to render threads without touching the engine.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ClockModel {
    pub utc_ref: i64,
    pub mono_ref: i64,
    pub drift_ppm: f64,
    pub slew_start: i64,
    pub slew_end: i64,
    pub slew_total: i64,
}

impl ClockModel {
    /// A clock that reads the host wall clock `wall` at monotonic `mono`.
    pub const fn bootstrap(mono: i64, wall: i64) -> Self {
        ClockModel {
            utc_ref: wall,
            mono_ref: mono,
            drift_ppm: 0.0,
            slew_start: 0,
            slew_end: 0,
            slew_total: 0,
        }
    }

    /// UTC ns at monotonic `mono`. The drift and slew terms are fractions of
    /// the elapsed time, summed before their one truncation: per ns of `mono`
    /// they move by at most 200 ppm + 4 ms / 750 ms, well under 1 ns, so the
    /// reading never steps back between corrections. Truncating each term on
    /// its own let both drop 1 ns on the same step (`utc_ns(m + 1) =
    /// utc_ns(m) - 1`).
    pub fn utc_ns(&self, mono: i64) -> i64 {
        let elapsed = mono.saturating_sub(self.mono_ref);
        let fraction = elapsed as f64 * (self.drift_ppm / 1e6) + self.slew_f64(mono);
        self.utc_ref
            .saturating_add(elapsed)
            .saturating_add(fraction as i64)
    }

    /// The part of the current slew not yet applied at `mono`, ns (what the
    /// reading is still off from the observation it is converging on).
    pub fn slew_remaining_ns(&self, mono: i64) -> i64 {
        self.slew_total.saturating_sub(self.slew_ns(mono))
    }

    fn slew_ns(&self, mono: i64) -> i64 {
        if self.slew_end <= self.slew_start || mono <= self.slew_start {
            return 0;
        }
        if mono >= self.slew_end {
            return self.slew_total;
        }
        self.slew_f64(mono) as i64
    }

    /// The slew applied at `mono`, before truncation.
    fn slew_f64(&self, mono: i64) -> f64 {
        if self.slew_end <= self.slew_start || mono <= self.slew_start {
            return 0.0;
        }
        if mono >= self.slew_end {
            return self.slew_total as f64;
        }
        let span = self.slew_end.saturating_sub(self.slew_start) as f64;
        let progress = mono.saturating_sub(self.slew_start) as f64 / span;
        self.slew_total as f64 * progress
    }
}

/// Status snapshot.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Status {
    pub state: State,
    pub uncertainty_ms: f64,
    pub network_bound_ms: f64,
    pub drift_bound_ms: f64,
    pub drift_ppm: f64,
    /// Age of the last observation (or seed), ms; 999,999 before any.
    pub age_ms: f64,
    /// Residual of the last observation (or the seeded offset), ms.
    pub last_offset_ms: f64,
}

/// Persisted warm-start values (spec 10.8).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct WarmCache {
    /// Disciplined UTC minus the host wall clock at save time, ms.
    pub offset_ms: f64,
    pub uncertainty_ms: f64,
    pub drift_ppm: f64,
    pub saved_wall_ms: i64,
}

impl WarmCache {
    /// Whether every field is finite and in bounds, and the cache is younger
    /// than 7 days (and not from the future) at `now_wall_ms`.
    pub fn usable(&self, now_wall_ms: i64) -> bool {
        const DAY_MS: f64 = 86_400_000.0;
        let age = now_wall_ms.saturating_sub(self.saved_wall_ms);
        self.offset_ms.is_finite()
            && self.uncertainty_ms.is_finite()
            && self.drift_ppm.is_finite()
            && self.offset_ms.abs() <= DAY_MS
            && (0.0..=DAY_MS).contains(&self.uncertainty_ms)
            && self.drift_ppm.abs() <= 1000.0
            && (0..CACHE_MAX_AGE_MS).contains(&age)
    }

    /// Seeded network bound at `now_wall_ms`.
    pub fn seed_bound_ms(&self, now_wall_ms: i64) -> f64 {
        let age_s = (now_wall_ms.saturating_sub(self.saved_wall_ms).max(0)) as f64 / 1000.0;
        let drift_ms = self.drift_ppm.abs() * age_s / 1000.0;
        sqrt(self.uncertainty_ms * self.uncertainty_ms + drift_ms * drift_ms)
            + CACHE_DRIFT_FLOOR_PPM * age_s / 1000.0
    }
}

/// Square root without std (Newton from a bit-level first guess; exact for
/// perfect squares, within 1 ulp otherwise). Non-positive or NaN input gives 0.
pub fn sqrt(x: f64) -> f64 {
    if x.is_nan() || x <= 0.0 {
        return 0.0;
    }
    if x.is_infinite() {
        return x;
    }
    let mut y = f64::from_bits((x.to_bits() >> 1).saturating_add(0x1FF8_0000_0000_0000));
    for _ in 0..6 {
        y = 0.5 * (y + x / y);
    }
    y
}

/// Model, observation history and bounds.
#[derive(Clone, Copy, Debug)]
pub struct Discipline {
    pub model: ClockModel,
    network_bound_ms: f64,
    last_offset_ms: f64,
    last_obs_mono: Option<i64>,
    points: [(i64, i64); DRIFT_POINTS],
    n_points: usize,
    /// Set by a resume until the next observation: the state reads HOLDOVER
    /// and the bound carries `resume_bound_ms` (spec 10.1).
    resumed: bool,
    resume_bound_ms: f64,
    /// Bound-only rate evidence (spec 10.4): the last live observation the
    /// rate is measured from, as its point on the true line and its network
    /// bound `(mono, utc, bound)`, cleared by a resume; the last measurement
    /// when it was outside the drift clamp, ppm; the evidence, `(measured
    /// drift ppm, its tolerance ppm)`; the last observation's carry, ms. The
    /// correction model never reads them.
    rate_anchor: Option<(i64, i64, f64)>,
    rate_outside: Option<f64>,
    rate_evidence: Option<(f64, f64)>,
    carry_ms: f64,
}

impl Discipline {
    /// Unsynced clock reading the host wall clock.
    pub const fn new(mono: i64, wall: i64) -> Self {
        Discipline {
            model: ClockModel::bootstrap(mono, wall),
            network_bound_ms: BOOTSTRAP_NETWORK_BOUND_MS,
            last_offset_ms: 0.0,
            last_obs_mono: None,
            points: [(0, 0); DRIFT_POINTS],
            n_points: 0,
            resumed: false,
            resume_bound_ms: 0.0,
            rate_anchor: None,
            rate_outside: None,
            rate_evidence: None,
            carry_ms: 0.0,
        }
    }

    fn rebase(&mut self, mono: i64) {
        let utc = self.model.utc_ns(mono);
        self.model.utc_ref = utc;
        self.model.mono_ref = mono;
        self.model.slew_start = 0;
        self.model.slew_end = 0;
        self.model.slew_total = 0;
    }

    /// Folds a residual in at `mono`: slew within 50 ms, step beyond. Returns
    /// whether it stepped.
    fn correct(&mut self, mono: i64, residual_ns: i64) -> bool {
        let r_ms = (residual_ns as f64 / NS_PER_MS).abs();
        if r_ms <= SLEW_LIMIT_MS {
            let dur_ms = if r_ms <= 4.0 {
                750.0
            } else {
                (r_ms / 4.0 * 1000.0).clamp(1000.0, 10_000.0)
            };
            self.model.slew_start = mono;
            self.model.slew_end = mono.saturating_add((dur_ms * NS_PER_MS) as i64);
            self.model.slew_total = residual_ns;
            false
        } else {
            self.model.utc_ref = self.model.utc_ref.saturating_add(residual_ns);
            true
        }
    }

    /// Applies a round's observation. A round older than the last re-anchor is
    /// ignored (returns false).
    pub fn apply(&mut self, obs: &Observation) -> bool {
        if obs.mono < self.model.mono_ref {
            return false;
        }
        self.rebase(obs.mono);
        let residual = obs.utc.saturating_sub(self.model.utc_ref);
        self.last_offset_ms = residual as f64 / NS_PER_MS;
        self.network_bound_ms = obs.network_bound_ms;
        if self.correct(obs.mono, residual) {
            self.n_points = 0;
            self.model.drift_ppm = 0.0;
        }
        self.last_obs_mono = Some(obs.mono);
        self.resumed = false;
        self.resume_bound_ms = 0.0;
        if self.n_points == DRIFT_POINTS {
            self.points.copy_within(1.., 0);
            self.n_points = DRIFT_POINTS.saturating_sub(1);
        }
        if let Some(slot) = self.points.get_mut(self.n_points) {
            *slot = (obs.mono, obs.utc);
            self.n_points = self.n_points.saturating_add(1);
        }
        self.model.drift_ppm = self.drift_ppm().clamp(-MAX_DRIFT_PPM, MAX_DRIFT_PPM);
        self.measure_rate(obs);
        true
    }

    /// The drift the host clock showed between two live observations at least
    /// [`RATE_BASELINE_NS`] apart, from the observations alone (so a step,
    /// which clears the model's drift history, does not hide it). Evidence
    /// only when this and the previous measurement are both outside the clamp
    /// on the same side: a drift repeats, while one offset jump or outlier
    /// between rounds (a path change, a missed sub-second pause) reads outside
    /// once, then inside or on the other side. A clock inside the clamp keeps
    /// the bound it always had.
    fn measure_rate(&mut self, obs: &Observation) {
        let carry = obs.carry_ns.max(0);
        self.carry_ms = carry as f64 / NS_PER_MS;
        let here = (
            obs.mono.saturating_sub(carry),
            obs.utc.saturating_sub(carry),
            obs.network_bound_ms,
        );
        let Some((m0, u0, b0)) = self.rate_anchor else {
            self.rate_anchor = Some(here);
            return;
        };
        let dm = here.0.saturating_sub(m0);
        if dm < RATE_BASELINE_NS {
            return;
        }
        let du = here.1.saturating_sub(u0);
        let span = dm as f64;
        let measured = du.saturating_sub(dm) as f64 / span * 1e6;
        let tolerance = (obs.network_bound_ms + b0) * NS_PER_MS / span * 1e6;
        let outside = measured.abs() > MAX_DRIFT_PPM;
        let repeated = self
            .rate_outside
            .is_some_and(|before| (before > 0.0) == (measured > 0.0));
        self.rate_evidence = (outside && repeated).then_some((measured, tolerance));
        self.rate_outside = outside.then_some(measured);
        self.rate_anchor = Some(here);
    }

    /// The drift term of the bound at `age_ms`: the model's drift over the
    /// age; or, when two agreeing measurements put the clock outside the
    /// clamp, the larger of that and the drift the model leaves uncorrected over the
    /// age plus the clock's whole drift over the last observation's carry
    /// (each widened by the measurement's tolerance: both observations'
    /// network bounds over its span).
    fn drift_bound_ms(&self, age_ms: f64) -> f64 {
        let d = self.model.drift_ppm;
        let model = d.abs() * age_ms / 1e6;
        self.rate_evidence.map_or(model, |(measured, tolerance)| {
            let unmodelled = ((measured - d).abs() + tolerance) * age_ms;
            let carried = (measured.abs() + tolerance) * self.carry_ms;
            model.max((unmodelled + carried) / 1e6)
        })
    }

    fn drift_ppm(&self) -> f64 {
        let pts = self.points.get(..self.n_points).unwrap_or(&[]);
        let Some(&(x0, y0)) = pts.first() else {
            return 0.0;
        };
        if pts.len() < 2 {
            return 0.0;
        }
        let n = pts.len() as f64;
        let (mut sx, mut se) = (0.0, 0.0);
        for &(x, y) in pts {
            let dx = x.saturating_sub(x0) as f64;
            sx += dx;
            se += y.saturating_sub(y0).saturating_sub(x.saturating_sub(x0)) as f64;
        }
        let (mx, me) = (sx / n, se / n);
        let (mut num, mut den) = (0.0, 0.0);
        for &(x, y) in pts {
            let dx = x.saturating_sub(x0) as f64 - mx;
            let de = y.saturating_sub(y0).saturating_sub(x.saturating_sub(x0)) as f64 - me;
            num += dx * de;
            den += dx * dx;
        }
        if den == 0.0 {
            0.0
        } else {
            num / den * 1e6
        }
    }

    /// Seeds from a usable warm-start cache at `(mono, wall)`; false if unusable.
    pub fn seed(&mut self, cache: &WarmCache, mono: i64, wall: i64) -> bool {
        let wall_ms = wall.div_euclid(1_000_000);
        if !cache.usable(wall_ms) {
            return false;
        }
        self.rebase(mono);
        let target = wall.saturating_add((cache.offset_ms * NS_PER_MS) as i64);
        let residual = target.saturating_sub(self.model.utc_ref);
        self.correct(mono, residual);
        self.last_offset_ms = cache.offset_ms;
        self.model.drift_ppm = cache.drift_ppm.clamp(-MAX_DRIFT_PPM, MAX_DRIFT_PPM);
        self.network_bound_ms = cache.seed_bound_ms(wall_ms);
        // Backdated past the holdover limit: a seed is less trustworthy than a
        // live round, and the state says so until the first one lands.
        self.last_obs_mono = Some(mono.saturating_sub(61_000_000_000));
        true
    }

    /// Cache to persist at `(mono, wall)`; `None` before any observation. The
    /// offset is the clock's target (the reading once the current slew has
    /// landed), the bound the observation's network bound.
    pub fn snapshot(&self, mono: i64, wall: i64) -> Option<WarmCache> {
        self.last_obs_mono?;
        let target = self
            .model
            .utc_ns(mono)
            .saturating_add(self.model.slew_remaining_ns(mono));
        Some(WarmCache {
            offset_ms: target.saturating_sub(wall) as f64 / NS_PER_MS,
            uncertainty_ms: self.network_bound_ms,
            drift_ppm: self.model.drift_ppm,
            saved_wall_ms: wall.div_euclid(1_000_000),
        })
    }

    /// The host detected a suspend at `mono` that lasted `slept_ns`;
    /// `mono_counted` says whether the host's monotonic clock kept counting
    /// through it. Changes nothing below [`RESUME_MIN_NS`]. The reading moves
    /// on by a sleep mono missed, as it did by itself through one mono
    /// counted: offline, a battle long over would count down otherwise.
    /// Returns false before the first observation. Otherwise the state reads
    /// HOLDOVER until the next one, with the bound widened by the crystal
    /// floor over the sleep (`mono_counted`) or by the whole sleep (the wall
    /// clock measured it, and one set forward by hand looks the same).
    pub fn mark_resumed(&mut self, slept_ns: i64, mono_counted: bool) -> bool {
        if slept_ns < RESUME_MIN_NS {
            return false;
        }
        if !mono_counted {
            self.model.utc_ref = self.model.utc_ref.saturating_add(slept_ns);
            // Points from before the sleep lie on another line.
            self.n_points = 0;
        }
        if self.last_obs_mono.is_none() {
            return false;
        }
        let slept_ms = slept_ns as f64 / NS_PER_MS;
        let extra = if mono_counted {
            CACHE_DRIFT_FLOOR_PPM * slept_ms / 1e6
        } else {
            slept_ms
        };
        self.resumed = true;
        self.resume_bound_ms += extra;
        // A monotonic clock that missed the sleep cannot span it.
        self.rate_anchor = None;
        true
    }

    /// Status at monotonic `mono` as reported to the UI: the bound covers the
    /// part of the current slew not yet applied (the reading is that far from
    /// the observation it converges on) and the drift of a host clock
    /// measured outside the clamp.
    pub fn status(&self, mono: i64) -> Status {
        let slew_ms = (self.model.slew_remaining_ns(mono) as f64 / NS_PER_MS).abs();
        self.status_with(mono, slew_ms, true)
    }

    /// Status once the current slew has landed, with the model's drift only:
    /// what the policy decides on. A local correction in progress and a host
    /// clock running outside the clamp say nothing about the network, and
    /// more or wider rounds would only increase network traffic.
    pub fn settled_status(&self, mono: i64) -> Status {
        self.status_with(mono, 0.0, false)
    }

    fn status_with(&self, mono: i64, slew_ms: f64, rate_evidence: bool) -> Status {
        let age_ms = self
            .last_obs_mono
            .map_or(999_999.0, |t| mono.saturating_sub(t) as f64 / NS_PER_MS);
        let drift_bound_ms = if rate_evidence {
            self.drift_bound_ms(age_ms)
        } else {
            self.model.drift_ppm.abs() * age_ms / 1e6
        };
        let resume_ms = if self.resumed {
            self.resume_bound_ms
        } else {
            0.0
        };
        let uncertainty_ms = self.network_bound_ms
            + drift_bound_ms
            + slew_ms
            + resume_ms
            + PRESENTATION_BOUND_MS
            + SCHEDULER_BOUND_MS;
        let state = if self.last_obs_mono.is_none() {
            State::Unsynced
        } else if age_ms > HOLDOVER_AFTER_MS || self.resumed {
            State::Holdover
        } else if uncertainty_ms <= GREEN_MS {
            State::Green
        } else if uncertainty_ms <= YELLOW_MS {
            State::Yellow
        } else {
            State::Red
        };
        Status {
            state,
            uncertainty_ms,
            network_bound_ms: self.network_bound_ms,
            drift_bound_ms,
            drift_ppm: self.model.drift_ppm,
            age_ms,
            last_offset_ms: self.last_offset_ms,
        }
    }
}

/// A disciplined clock fed sample by sample (the browser's HTTPS rounds and the
/// estimator vectors): `add_exchange` per answer, `end_round` per burst.
#[derive(Clone, Copy, Debug)]
pub struct RoundClock {
    pub discipline: Discipline,
    samples: [super::filter::Sample; super::filter::MAX_ROUND_SAMPLES],
    n: usize,
    last_accepted: u8,
    /// Whether the last round moved the clock ([`RoundClock::ladder_ms`]).
    last_applied: bool,
    /// The resume boundary ([`before_resume`]).
    boundary: Option<i64>,
}

impl RoundClock {
    /// Unsynced, reading the host wall clock.
    pub const fn new(mono: i64, wall: i64) -> Self {
        RoundClock {
            discipline: Discipline::new(mono, wall),
            samples: [super::filter::Sample {
                host: 0,
                t4_mono: 0,
                utc_at_t4: 0,
                delay_ns: 0,
            }; super::filter::MAX_ROUND_SAMPLES],
            n: 0,
            last_accepted: 0,
            last_applied: false,
            boundary: None,
        }
    }

    /// One exchange of server `host` (any id that tells servers apart). False
    /// when dropped (round-trip over the cap, impossible server stamps, more
    /// than [`ROUND_SPAN_NS`] older than the round's newest sample, the round
    /// is full, or the request
    /// was stamped at or before the resume boundary: see
    /// [`RoundClock::on_resume`]).
    #[allow(clippy::too_many_arguments)]
    pub fn add_exchange(
        &mut self,
        host: u8,
        t1_wall: i64,
        t1_mono: i64,
        t2: i64,
        t3: i64,
        t4_wall: i64,
        t4_mono: i64,
    ) -> bool {
        let _ = t4_wall; // the local interval is the monotonic one (10.2)
        if before_resume(t1_mono, self.boundary) {
            return false;
        }
        let Some(sample) =
            super::filter::Sample::from_exchange(host, t1_wall, t1_mono, t2, t3, t4_mono)
        else {
            return false;
        };
        let newest = self
            .samples
            .iter()
            .take(self.n)
            .fold(sample.t4_mono, |t, s| t.max(s.t4_mono));
        let oldest = newest.saturating_sub(ROUND_SPAN_NS);
        if sample.t4_mono < oldest {
            return false;
        }
        let mut kept = 0_usize;
        for i in 0..self.n {
            let Some(s) = self.samples.get(i).copied() else {
                break;
            };
            if s.t4_mono >= oldest {
                if let Some(slot) = self.samples.get_mut(kept) {
                    *slot = s;
                }
                kept = kept.saturating_add(1);
            }
        }
        self.n = kept;
        let Some(slot) = self.samples.get_mut(self.n) else {
            return false;
        };
        *slot = sample;
        self.n = self.n.saturating_add(1);
        true
    }

    /// Filters the samples added since the last call and applies the result.
    /// Returns `(applied, accepted)`.
    pub fn end_round(&mut self) -> (bool, u8) {
        let obs = super::filter::filter_round(self.samples.get(..self.n).unwrap_or(&[]));
        self.n = 0;
        let accepted = obs.map_or(0, |o| o.accepted);
        self.last_accepted = accepted;
        self.last_applied = obs.is_some_and(|o| self.discipline.apply(&o));
        (self.last_applied, accepted)
    }

    /// A detected suspend of `slept_ns`, noticed at monotonic `at_mono` (see
    /// [`Discipline::mark_resumed`]). From a suspend of at least
    /// [`RESUME_MIN_NS`] on, the samples of the round in progress are dropped
    /// and every exchange whose request was stamped at or before `at_mono` is
    /// refused, even before the first observation: a reply read after the
    /// wake may carry pre-sleep server time over a monotonic interval that did
    /// not see the sleep. Only an exchange stamped strictly after `at_mono`
    /// clears HOLDOVER.
    pub fn on_resume(&mut self, slept_ns: i64, mono_counted: bool, at_mono: i64) -> bool {
        let marked = self.discipline.mark_resumed(slept_ns, mono_counted);
        if slept_ns >= RESUME_MIN_NS {
            self.n = 0;
            self.boundary = raise_boundary(self.boundary, at_mono);
        }
        marked
    }

    /// Whether a request stamped at `mono` would be past the resume boundary
    /// (a host on a coarse clock waits for this before it sends).
    pub const fn fresh(&self, mono: i64) -> bool {
        !before_resume(mono, self.boundary)
    }

    /// Delay from `mono` until the next round (the 15 / 30 / 57 s ladder), ms,
    /// from the settled status like the engine's policy (spec 10.4): a
    /// correction still slewing in is not network doubt. The rung counts from
    /// the last round's observation when it had one, never below 0.
    pub fn ladder_ms(&self, mono: i64) -> i64 {
        let settled = self.discipline.settled_status(mono);
        let age_ms = if self.last_applied {
            settled.age_ms as i64
        } else {
            0
        };
        super::engine::ladder_ms(&settled)
            .saturating_sub(age_ms)
            .max(0)
    }

    /// Servers kept by the last round.
    pub fn last_accepted(&self) -> u8 {
        self.last_accepted
    }
}
