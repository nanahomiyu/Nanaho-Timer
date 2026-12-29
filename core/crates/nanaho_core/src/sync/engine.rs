//! Sans-IO sync policy (spec 10.5 / 10.6): which server to probe and when.
//!
//! The host drives it: `poll(now)` until it returns `Wait`, dispatch each `Send`
//! (resolve, build `request_packet(t1)` per address, send, receive), report the
//! outcome with `on_reply` / `on_no_reply`, and publish `last_report()` after
//! `Done`. One round at a time; nothing here blocks or allocates.

use super::clock::{
    before_resume, raise_boundary, ClockModel, Discipline, State, Status, WarmCache,
};
use super::filter::{filter_round, Sample, MAX_ROUND_SAMPLES};
use super::packet::{kod_backoff_s, parse_reply, Parsed};
use super::pools::{
    host_hourly_budget, host_min_interval_ms, Family, HOST_COUNT, NICT, NICT_HOURLY_BUDGET,
};

const MS: i64 = 1_000_000;
const HOUR_NS: i64 = 3_600_000_000_000;
/// Cold-start floor of agreeing servers before the round is trusted.
pub const MIN_CONSENSUS_SERVERS: u8 = 3;
/// Uncertainty above which steady rounds use the wide pool.
pub const STEADY_WIDEN_ABOVE_MS: f64 = 18.0;
/// Minimum spacing of warm-start cache writes.
pub const PERSIST_INTERVAL_NS: i64 = 30_000_000_000;
/// Extra time past a probe's timeout before the engine gives up on the host
/// reporting it.
const TIMEOUT_GRACE_NS: i64 = 2_000_000_000;
/// How long after its poll a host may still put a Send's datagram on the
/// wire (slow DNS, a flow coming up); a later one is reported with
/// `on_no_reply` and never sent (spec 10.2). The courtesy spacing adds it, so
/// the limits of 10.6 hold at the socket, not just at dispatch.
pub const LATE_SEND_NS: i64 = 500_000_000;
/// Probe capacity of one round.
pub const MAX_PROBES: usize = 64;

/// Why a round runs (spec 10.5 table).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum RoundKind {
    Cold = 0,
    Widen = 1,
    Steady = 2,
    SteadyWide = 3,
    Retry = 4,
    Manual = 5,
}

impl RoundKind {
    /// Stable name for vectors and logs.
    pub const fn name(self) -> &'static str {
        match self {
            RoundKind::Cold => "cold",
            RoundKind::Widen => "widen",
            RoundKind::Steady => "steady",
            RoundKind::SteadyWide => "steady_wide",
            RoundKind::Retry => "retry",
            RoundKind::Manual => "manual",
        }
    }
}

/// Next thing the host must do.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Action {
    /// Probe `host` now; report with `token` within `timeout_ms`.
    Send {
        host: u8,
        token: u32,
        timeout_ms: u32,
    },
    /// A round finished: publish `last_report()`, then poll again.
    Done,
    /// Nothing to do before monotonic `until` (or the next reply / timeout).
    Wait { until: i64 },
}

/// Result of one round.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct RoundReport {
    pub kind: RoundKind,
    pub family: Family,
    pub status: Status,
    /// Servers kept by the falseticker filter (0 when nothing answered).
    pub accepted: u8,
    /// Bit `h` set when host id `h` was kept.
    pub kept_mask: u32,
    /// Valid samples in the round.
    pub samples: u8,
    /// Whether the host should write `snapshot()` to its warm-start store now.
    pub persist: bool,
    /// Monotonic instant the round ended.
    pub ended: i64,
}

/// What `on_reply` did with a reply (for host logs).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum ReplyOutcome {
    Sample = 0,
    Kod = 1,
    Rejected = 2,
    TooSlow = 3,
    Ignored = 4,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum ProbeState {
    Pending,
    Sent,
    Done,
}

#[derive(Clone, Copy)]
struct Probe {
    host: u8,
    at: i64,
    deadline: i64,
    state: ProbeState,
}

const IDLE_PROBE: Probe = Probe {
    host: 0,
    at: 0,
    deadline: 0,
    state: ProbeState::Done,
};

/// The sync engine: policy, courtesy limits, current round, disciplined clock.
#[derive(Clone)]
pub struct SyncEngine {
    clock: Discipline,
    detected: Family,
    forced: Option<Family>,
    cold_done: bool,
    running: bool,
    kind: RoundKind,
    family: Family,
    timeout_ms: u32,
    seq: u32,
    /// Rounds started so far ([`SyncEngine::round_id`]).
    rounds: u64,
    probes: [Probe; MAX_PROBES],
    n_probes: usize,
    samples: [Sample; MAX_ROUND_SAMPLES],
    n_samples: usize,
    next_round_at: i64,
    next_kind: Option<RoundKind>,
    manual_pending: bool,
    /// A round queued by a region change or a resume while a round ran; runs
    /// next even when that round is a manual one (unlike `request_resync`).
    followup: bool,
    /// The resume boundary (spec 10.1, [`before_resume`]): a reply to a
    /// request stamped at or before it is refused, and no Send is issued
    /// until the monotonic clock is past it.
    boundary: Option<i64>,
    last_send: [i64; HOST_COUNT],
    kod_until: [i64; HOST_COUNT],
    nict_sends: [i64; NICT_HOURLY_BUDGET],
    nict_head: usize,
    last_report: Option<RoundReport>,
    last_persist: Option<i64>,
}

/// Round parameters: `(rounds, burst, spacing_ms, timeout_ms, skip_nict)`.
pub(crate) const fn params(kind: RoundKind, uncertainty_ms: f64) -> (i64, i64, i64, u32, bool) {
    match kind {
        RoundKind::Cold | RoundKind::Widen => (1, 4, 2_000, 1_200, false),
        RoundKind::Steady => (1, if uncertainty_ms > 8.0 { 4 } else { 3 }, 90, 800, false),
        RoundKind::SteadyWide | RoundKind::Retry => (1, 5, 90, 800, true),
        RoundKind::Manual => (2, 5, 80, 800, false),
    }
}

/// Minimum spacing between two dispatches to `host` so the datagrams are at
/// least the host's published interval apart on the wire: a dispatch may leave
/// up to [`LATE_SEND_NS`] after its poll. 0 for hosts without a limit.
fn wire_spacing_ns(host: u8) -> i64 {
    let min = host_min_interval_ms(host).saturating_mul(MS);
    if min > 0 {
        min.saturating_add(LATE_SEND_NS)
    } else {
        0
    }
}

/// Steady-state sleep from a round's observation, or from its end when it has
/// none (15 / 30 / 57 s ladder). The top rung stays under
/// [`super::clock::HOLDOVER_AFTER_MS`]: the next round still needs its burst and
/// a reply, so a 60 s sleep read HOLDOVER before every healthy round.
pub fn ladder_ms(status: &Status) -> i64 {
    if status.state == State::Unsynced || status.uncertainty_ms > 20.0 {
        15_000
    } else if status.uncertainty_ms > 10.0 {
        30_000
    } else {
        57_000
    }
}

impl SyncEngine {
    /// A fresh engine at `(mono, wall)`: unsynced, the first poll starts the
    /// cold round against `forced` or else `detected`.
    pub fn new(mono: i64, wall: i64, detected: Family, forced: Option<Family>) -> Self {
        SyncEngine {
            clock: Discipline::new(mono, wall),
            detected,
            forced,
            cold_done: false,
            running: false,
            kind: RoundKind::Cold,
            family: detected,
            timeout_ms: 0,
            seq: 0,
            rounds: 0,
            probes: [IDLE_PROBE; MAX_PROBES],
            n_probes: 0,
            samples: [Sample {
                host: 0,
                t4_mono: 0,
                utc_at_t4: 0,
                delay_ns: 0,
            }; MAX_ROUND_SAMPLES],
            n_samples: 0,
            next_round_at: mono,
            next_kind: None,
            manual_pending: false,
            followup: false,
            boundary: None,
            last_send: [i64::MIN; HOST_COUNT],
            kod_until: [i64::MIN; HOST_COUNT],
            nict_sends: [i64::MIN; NICT_HOURLY_BUDGET],
            nict_head: 0,
            last_report: None,
            last_persist: None,
        }
    }

    /// Warm start from a persisted cache (before the first round).
    pub fn seed(&mut self, cache: &WarmCache, mono: i64, wall: i64) -> bool {
        self.clock.seed(cache, mono, wall)
    }

    /// The time zone's family changed (cold start only uses it).
    pub fn set_detected(&mut self, detected: Family) {
        self.detected = detected;
    }

    /// A Sync Region change: new pools plus an immediate manual round on them
    /// (right after the round in flight, a manual one included).
    pub fn set_region(&mut self, detected: Family, forced: Option<Family>) {
        self.detected = detected;
        self.forced = forced;
        self.queue_followup();
    }

    fn queue_followup(&mut self) {
        if self.running {
            self.followup = true;
        } else {
            self.manual_pending = true;
        }
    }

    /// The host detected a suspend that lasted `slept_ns` (measured: a
    /// sleep-inclusive clock against one that stops in sleep, or the wall
    /// clock against a monotonic clock that may have stopped), noticed at
    /// monotonic `at_mono`; `mono_counted` says whether the engine's monotonic
    /// clock kept counting through it. Below [`super::clock::RESUME_MIN_NS`]
    /// nothing happens (returns false). Otherwise (spec 10.1):
    ///
    /// - the clock reads HOLDOVER with a widened bound until the next
    ///   observation, moved on by a sleep the monotonic clock missed;
    /// - every exchange whose request was stamped at or before `at_mono` is
    ///   refused from now on: its reply may carry pre-sleep server time with
    ///   a monotonic interval that missed the sleep. That could leave the
    ///   clock a full sleep interval behind while reporting GREEN. `poll`
    ///   waits until the clock passes `at_mono` so no fresh request can
    ///   tie the boundary;
    /// - the round in flight is abandoned (no report; its tokens die), and
    ///   the next round is one manual round (also during the cold start: the
    ///   cold round and its widen are not run again), so no retry, widen or
    ///   second round chains from the wake.
    pub fn on_resume(&mut self, slept_ns: i64, mono_counted: bool, at_mono: i64) -> bool {
        if slept_ns < super::clock::RESUME_MIN_NS {
            return false;
        }
        self.boundary = raise_boundary(self.boundary, at_mono);
        self.clock.mark_resumed(slept_ns, mono_counted);
        if self.running {
            self.running = false;
            self.n_probes = 0;
            self.n_samples = 0;
            self.followup = false;
        }
        self.cold_done = true;
        self.next_kind = None;
        self.manual_pending = true;
        true
    }

    /// Re-sync button / resume: a manual round now, or right after the current
    /// round. Ignored while a manual round runs.
    pub fn request_resync(&mut self) {
        if !(self.running && self.kind == RoundKind::Manual) {
            self.manual_pending = true;
        }
    }

    /// Whether a manual round is queued or running (the UI disables Re-sync).
    pub fn manual_busy(&self) -> bool {
        self.manual_pending || self.followup || (self.running && self.kind == RoundKind::Manual)
    }

    /// The model render paths read (copy it out after every event).
    pub fn clock(&self) -> ClockModel {
        self.clock.model
    }

    /// Status at monotonic `mono`.
    pub fn status(&self, mono: i64) -> Status {
        self.clock.status(mono)
    }

    /// Warm-start values to persist (when `last_report().persist`).
    pub fn snapshot(&self, mono: i64, wall: i64) -> Option<WarmCache> {
        self.clock.snapshot(mono, wall)
    }

    /// Number of rounds started so far: the id of the round running (or of
    /// the last one). A host that wants the outcome of a user request (Re-sync,
    /// Sync Region) notes `round_id() + 1` when it asks: the round it asked for
    /// is the first to finish with an id at least that (an abandoned round
    /// never reports; spec 10.5).
    pub fn round_id(&self) -> u64 {
        self.rounds
    }

    /// Report of the last finished round.
    pub fn last_report(&self) -> Option<RoundReport> {
        self.last_report
    }

    fn nict_used(&self, at: i64) -> usize {
        self.nict_sends
            .iter()
            .filter(|&&t| t > at.saturating_sub(HOUR_NS.saturating_add(LATE_SEND_NS)) && t <= at)
            .count()
    }

    fn start_round(&mut self, now: i64) {
        let settled = self.clock.settled_status(now);
        let kind = if !self.cold_done {
            self.manual_pending = false;
            self.followup = false;
            RoundKind::Cold
        } else if self.manual_pending || self.followup {
            // A queued manual round supersedes the retry or widen the last
            // round chained: same pool (forced, else `auto`), larger burst,
            // so one round serves both.
            self.manual_pending = false;
            self.followup = false;
            RoundKind::Manual
        } else if let Some(k) = self.next_kind {
            k
        } else if settled.uncertainty_ms > STEADY_WIDEN_ABOVE_MS {
            RoundKind::SteadyWide
        } else {
            RoundKind::Steady
        };
        self.next_kind = None;
        let wide = self.forced.unwrap_or(Family::Auto);
        let family = match kind {
            RoundKind::Cold => self.forced.unwrap_or(self.detected),
            RoundKind::Widen => Family::Auto,
            RoundKind::Steady => Family::Cloudflare,
            RoundKind::SteadyWide | RoundKind::Retry | RoundKind::Manual => wide,
        };
        let (rounds, burst, spacing_ms, timeout_ms, skip_nict) =
            params(kind, settled.uncertainty_ms);
        self.kind = kind;
        self.family = family;
        self.timeout_ms = timeout_ms;
        self.seq = self.seq.wrapping_add(1) & 0x00FF_FFFF;
        self.rounds = self.rounds.saturating_add(1);
        self.n_probes = 0;
        self.n_samples = 0;
        self.running = true;

        let mut planned_last = self.last_send;
        let mut nict_planned = 0_usize;
        for b in 0..rounds.saturating_mul(burst) {
            let at = now.saturating_add(b.saturating_mul(spacing_ms).saturating_mul(MS));
            for &host in family.hosts() {
                if skip_nict && host == NICT {
                    continue;
                }
                let h = usize::from(host);
                if self.kod_until.get(h).is_some_and(|&t| at < t) {
                    continue;
                }
                let min = host_min_interval_ms(host).saturating_mul(MS);
                let last = planned_last.get(h).copied().unwrap_or(i64::MIN);
                if last != i64::MIN && at.saturating_sub(last) < min {
                    continue;
                }
                if let Some(cap) = host_hourly_budget(host) {
                    if self.nict_used(at).saturating_add(nict_planned) >= cap {
                        continue;
                    }
                    nict_planned = nict_planned.saturating_add(1);
                }
                let Some(slot) = self.probes.get_mut(self.n_probes) else {
                    continue;
                };
                *slot = Probe {
                    host,
                    at,
                    deadline: i64::MAX,
                    state: ProbeState::Pending,
                };
                self.n_probes = self.n_probes.saturating_add(1);
                if let Some(l) = planned_last.get_mut(h) {
                    *l = at;
                }
            }
        }
    }

    /// The round running, if any (`None` between rounds).
    pub fn running_kind(&self) -> Option<RoundKind> {
        self.running.then_some(self.kind)
    }

    /// The next action at monotonic `now`.
    pub fn poll(&mut self, now: i64) -> Action {
        if let Some(b) = self.boundary.filter(|&b| before_resume(now, Some(b))) {
            // A Send stamped now could tie the resume boundary and be refused.
            return Action::Wait {
                until: b.saturating_add(1),
            };
        }
        if !self.running {
            let due = self.manual_pending
                || self.followup
                || self.next_kind.is_some()
                || now >= self.next_round_at;
            if !due {
                return Action::Wait {
                    until: self.next_round_at,
                };
            }
            self.start_round(now);
        }
        let mut earliest = i64::MAX;
        let mut open = false;
        for i in 0..self.n_probes {
            let Some(p) = self.probes.get(i).copied() else {
                break;
            };
            let h = usize::from(p.host);
            match p.state {
                ProbeState::Done => {}
                ProbeState::Sent if now >= p.deadline => {
                    if let Some(q) = self.probes.get_mut(i) {
                        q.state = ProbeState::Done;
                    }
                }
                ProbeState::Sent => {
                    open = true;
                    earliest = earliest.min(p.deadline);
                }
                ProbeState::Pending => {
                    let backed_off = self.kod_until.get(h).is_some_and(|&t| now < t);
                    let over_budget =
                        host_hourly_budget(p.host).is_some_and(|cap| self.nict_used(now) >= cap);
                    if backed_off || over_budget {
                        if let Some(q) = self.probes.get_mut(i) {
                            q.state = ProbeState::Done;
                        }
                        continue;
                    }
                    let last = self.last_send.get(h).copied().unwrap_or(i64::MIN);
                    let ready = if last == i64::MIN {
                        p.at
                    } else {
                        p.at.max(last.saturating_add(wire_spacing_ns(p.host)))
                    };
                    if ready <= now {
                        let deadline = now
                            .saturating_add(i64::from(self.timeout_ms).saturating_mul(MS))
                            .saturating_add(TIMEOUT_GRACE_NS);
                        if let Some(q) = self.probes.get_mut(i) {
                            q.state = ProbeState::Sent;
                            q.deadline = deadline;
                        }
                        if let Some(l) = self.last_send.get_mut(h) {
                            *l = now;
                        }
                        if host_hourly_budget(p.host).is_some() {
                            if let Some(slot) = self.nict_sends.get_mut(self.nict_head) {
                                *slot = now;
                            }
                            self.nict_head = self.nict_head.saturating_add(1) % NICT_HOURLY_BUDGET;
                        }
                        #[allow(clippy::cast_possible_truncation)]
                        let token = (self.seq << 8) | (i as u32);
                        return Action::Send {
                            host: p.host,
                            token,
                            timeout_ms: self.timeout_ms,
                        };
                    }
                    open = true;
                    earliest = earliest.min(ready);
                }
            }
        }
        if open {
            return Action::Wait { until: earliest };
        }
        self.finish(now);
        Action::Done
    }

    fn probe_for(&mut self, token: u32) -> Option<usize> {
        let idx = (token & 0xFF) as usize;
        if !self.running || token >> 8 != self.seq || idx >= self.n_probes {
            return None;
        }
        let p = self.probes.get_mut(idx)?;
        if p.state != ProbeState::Sent {
            return None;
        }
        p.state = ProbeState::Done;
        Some(idx)
    }

    /// A reply to probe `token`, sent at `(t1_wall, t1_mono)` and received at
    /// `(t4_wall, t4_mono)`. Late replies (another round, already timed out) are
    /// ignored.
    pub fn on_reply(
        &mut self,
        token: u32,
        bytes: &[u8],
        t1_wall: i64,
        t1_mono: i64,
        t4_wall: i64,
        t4_mono: i64,
    ) -> ReplyOutcome {
        let Some(idx) = self.probe_for(token) else {
            return ReplyOutcome::Ignored;
        };
        if before_resume(t1_mono, self.boundary) {
            // Stamped at or before a resume (spec 10.1): the probe is spent,
            // the reply says nothing about the clock after the sleep.
            return ReplyOutcome::Ignored;
        }
        let host = self.probes.get(idx).map_or(0, |p| p.host);
        match parse_reply(bytes, t1_wall) {
            Parsed::Ok(r) => {
                let _ = t4_wall; // the local interval is the monotonic one (10.2)
                let Some(sample) =
                    Sample::from_exchange(host, t1_wall, t1_mono, r.t2_ns, r.t3_ns, t4_mono)
                else {
                    return ReplyOutcome::TooSlow;
                };
                if let Some(slot) = self.samples.get_mut(self.n_samples) {
                    *slot = sample;
                    self.n_samples = self.n_samples.saturating_add(1);
                }
                ReplyOutcome::Sample
            }
            Parsed::Kiss(code) => {
                let until =
                    t4_mono.saturating_add(kod_backoff_s(code).saturating_mul(1_000_000_000));
                // A later, shorter KoD (another outstanding probe) never
                // shortens a backoff already in force.
                if let Some(k) = self.kod_until.get_mut(usize::from(host)) {
                    *k = (*k).max(until);
                }
                for p in self.probes.iter_mut().take(self.n_probes) {
                    if p.host == host && p.state == ProbeState::Pending {
                        p.state = ProbeState::Done;
                    }
                }
                ReplyOutcome::Kod
            }
            Parsed::Rejected(_) => ReplyOutcome::Rejected,
        }
    }

    /// Probe `token` got no usable answer (timeout, DNS or socket failure).
    pub fn on_no_reply(&mut self, token: u32) {
        let _ = self.probe_for(token);
    }

    fn finish(&mut self, now: i64) {
        self.running = false;
        let obs = filter_round(self.samples.get(..self.n_samples).unwrap_or(&[]));
        let applied = obs.filter(|o| self.clock.apply(o));
        let accepted = obs.map_or(0, |o| o.accepted);
        // Reported with the slew still to land; the policy decides on the
        // settled bound (a local correction says nothing about the network).
        let status = self.clock.status(now);
        let settled = self.clock.settled_status(now);
        match self.kind {
            RoundKind::Cold => {
                self.cold_done = true;
                let weak = matches!(settled.state, State::Unsynced | State::Red)
                    || accepted < MIN_CONSENSUS_SERVERS;
                if weak && self.forced.is_none() && self.family != Family::Auto {
                    self.next_kind = Some(RoundKind::Widen);
                }
            }
            RoundKind::Steady | RoundKind::SteadyWide => {
                if settled.state == State::Unsynced || accepted == 0 {
                    self.next_kind = Some(RoundKind::Retry);
                }
            }
            RoundKind::Widen | RoundKind::Retry | RoundKind::Manual => {}
        }
        // HOLDOVER counts from the observation, and so does the rung: the
        // bursts after it may have gone unanswered (spec 10.5).
        self.next_round_at = applied
            .map_or(now, |o| o.mono)
            .saturating_add(ladder_ms(&settled).saturating_mul(MS))
            .max(now);
        let healthy = !matches!(settled.state, State::Unsynced | State::Holdover);
        let persist = healthy
            && self
                .last_persist
                .is_none_or(|t| now.saturating_sub(t) >= PERSIST_INTERVAL_NS);
        if persist {
            self.last_persist = Some(now);
        }
        #[allow(clippy::cast_possible_truncation)]
        let samples = self.n_samples.min(255) as u8;
        self.last_report = Some(RoundReport {
            kind: self.kind,
            family: self.family,
            status,
            accepted,
            kept_mask: obs.map_or(0, |o| o.kept_mask),
            samples,
            persist,
            ended: now,
        });
    }
}
