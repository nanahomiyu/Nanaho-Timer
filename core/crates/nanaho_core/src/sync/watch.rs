//! The browser app's suspend watch and its round clock (spec 10.9).
//!
//! A browser has only `performance.now()` (which stops in sleep on some
//! platforms and counts it on others) and the device wall clock, and its
//! timers are throttled while the page is hidden. [`SuspendWatch`] turns
//! readings of both clocks at host events into resume reports;
//! [`BrowserClock`] puts it in front of a [`RoundClock`] so that every
//! exchange and every round end carries a fresh reading and is checked
//! against it first. However the page's callbacks are ordered at a wake, a
//! reply captured before the sleep meets the resume boundary before it can
//! reach the clock: the host never decides the order.

use super::clock::{RoundClock, RESUME_MIN_NS};

/// Heartbeat period of the browser host, ns.
pub const HEARTBEAT_NS: i64 = 2_000_000_000;
/// A visible page's heartbeat at least this late reads as a suspend that the
/// monotonic clock counted (Windows browsers keep `performance.now()` running
/// through sleep, so the clocks never diverge there).
pub const LATE_HEARTBEAT_NS: i64 = 5_000_000_000;

/// The server times a browser exchange may carry, Unix ms: 2020 up to 2100.
/// HTTPS gives a bare number (no NTP era to resolve), so a page answering in
/// seconds or microseconds, or a captive portal's text, must not read as a date.
const SERVER_MS: core::ops::Range<f64> = 1_577_836_800_000.0..4_102_444_800_000.0;

/// A resume the watch saw: `slept_ns` and whether mono counted it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Wake {
    pub slept_ns: i64,
    pub mono_counted: bool,
}

/// Suspend detection from host readings (spec 10.9). Two rules:
///
/// - the wall clock advanced at least [`RESUME_MIN_NS`] more than mono
///   since the previous reading (any event, visible or not): a sleep mono did
///   not count (or a forward wall step, which costs one round);
/// - the page has been visible since its last heartbeat (or since it became
///   visible) and that baseline is at least `HEARTBEAT_NS + LATE_HEARTBEAT_NS`
///   old: a sleep mono counted, of that lateness (or a long main-thread task).
///
/// Hiding the page drops the heartbeat baseline and showing it starts a new
/// one, so a throttled hidden tab (timers held for a minute) never reads as
/// late on its return.
#[derive(Clone, Copy, Debug, Default)]
pub struct SuspendWatch {
    last: Option<(i64, i64)>,
    beat: Option<i64>,
}

impl SuspendWatch {
    /// No reading yet: the first one only sets the baselines.
    pub const fn new() -> Self {
        SuspendWatch {
            last: None,
            beat: None,
        }
    }

    /// A reading of both clocks at any host event, `visible` the page's state
    /// now. Returns the resume it shows, if any (then the baselines restart
    /// here, so one wake is reported once).
    pub fn check(&mut self, wall: i64, mono: i64, visible: bool) -> Option<Wake> {
        let gap = self.last.map_or(0, |(w, m)| {
            wall.saturating_sub(w)
                .saturating_sub(mono.saturating_sub(m))
        });
        self.last = Some((wall, mono));
        if !visible {
            self.beat = None;
        }
        if gap >= RESUME_MIN_NS {
            self.beat = visible.then_some(mono);
            return Some(Wake {
                slept_ns: gap,
                mono_counted: false,
            });
        }
        let late = self.beat.map_or(i64::MIN, |b| {
            mono.saturating_sub(b).saturating_sub(HEARTBEAT_NS)
        });
        if late >= LATE_HEARTBEAT_NS {
            self.beat = Some(mono);
            return Some(Wake {
                slept_ns: late,
                mono_counted: true,
            });
        }
        None
    }

    /// The heartbeat fired: check, then restart the heartbeat baseline (only
    /// while visible).
    pub fn heartbeat(&mut self, wall: i64, mono: i64, visible: bool) -> Option<Wake> {
        let wake = self.check(wall, mono, visible);
        self.beat = visible.then_some(mono);
        wake
    }

    /// The page was hidden or shown: check, then drop (hidden) or restart
    /// (shown) the heartbeat baseline.
    pub fn visibility(&mut self, wall: i64, mono: i64, visible: bool) -> Option<Wake> {
        let wake = self.check(wall, mono, visible);
        self.beat = visible.then_some(mono);
        wake
    }
}

/// Which host event a reading belongs to.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Event {
    /// Any other moment (a round about to start).
    Check,
    Heartbeat,
    Visibility,
}

/// The browser's disciplined clock: a [`RoundClock`] behind a
/// [`SuspendWatch`]. Every entry point takes the host's current `(wall,
/// mono, visible)` reading and runs the watch first, so a resume is always
/// reported (and its boundary set) before the exchange or round end that
/// follows it in the same call.
#[derive(Clone, Copy, Debug)]
pub struct BrowserClock {
    pub clock: RoundClock,
    watch: SuspendWatch,
    resumes: u32,
}

impl BrowserClock {
    /// Unsynced, reading the host wall clock `wall` at monotonic `mono`; the
    /// watch's baselines start here.
    pub fn new(mono: i64, wall: i64, visible: bool) -> Self {
        let mut watch = SuspendWatch::new();
        let _ = watch.visibility(wall, mono, visible);
        BrowserClock {
            clock: RoundClock::new(mono, wall),
            watch,
            resumes: 0,
        }
    }

    /// A host event at `(wall, mono)`; true when it showed a resume (the
    /// clock then reads HOLDOVER and the round in progress lost its samples).
    pub fn observe(&mut self, event: Event, wall: i64, mono: i64, visible: bool) -> bool {
        let wake = match event {
            Event::Check => self.watch.check(wall, mono, visible),
            Event::Heartbeat => self.watch.heartbeat(wall, mono, visible),
            Event::Visibility => self.watch.visibility(wall, mono, visible),
        };
        let Some(w) = wake else {
            return false;
        };
        let _ = self.clock.on_resume(w.slept_ns, w.mono_counted, mono);
        self.resumes = self.resumes.wrapping_add(1);
        true
    }

    /// One exchange (see [`RoundClock::add_exchange`]), handed over at
    /// `(now_wall, now_mono)`: the watch runs first. Refused as well when the
    /// stamps are out of order (`t1 <= t4 <= now`, all on mono): a reading
    /// taken before the reply was stamped cannot vouch for it.
    ///
    /// `server_ms` is the server's integer ms receive stamp, read as the
    /// middle of its ms, and `dwell_ms` how long after it the reply left.
    /// Both are untrusted numbers from the page: they cross as f64 (an i64 of
    /// ns wraps modulo 2^64 on its way in from a `BigInt`) and are checked
    /// only here, a time outside [`SERVER_MS`] refused.
    #[allow(clippy::too_many_arguments)]
    pub fn add_exchange(
        &mut self,
        host: u8,
        t1_wall: i64,
        t1_mono: i64,
        server_ms: f64,
        dwell_ms: f64,
        t4_mono: i64,
        now_wall: i64,
        now_mono: i64,
        visible: bool,
    ) -> bool {
        let _ = self.observe(Event::Check, now_wall, now_mono, visible);
        if t1_mono > t4_mono || t4_mono > now_mono {
            return false;
        }
        if !SERVER_MS.contains(&server_ms) || !(0.0..f64::INFINITY).contains(&dwell_ms) {
            return false;
        }
        #[allow(clippy::cast_possible_truncation)]
        let (ms, dwell) = (server_ms as i64, (dwell_ms * 1e6) as i64);
        let t2 = ms.saturating_mul(1_000_000).saturating_add(500_000);
        let t3 = t2.saturating_add(dwell);
        self.clock
            .add_exchange(host, t1_wall, t1_mono, t2, t3, now_wall, t4_mono)
    }

    /// Ends the round at `(now_wall, now_mono)` after the watch ran: a resume
    /// seen here drops the round's samples first. `(applied, accepted)`.
    pub fn end_round(&mut self, now_wall: i64, now_mono: i64, visible: bool) -> (bool, u8) {
        let _ = self.observe(Event::Check, now_wall, now_mono, visible);
        self.clock.end_round()
    }

    /// Resumes reported so far (wraps): a host compares counts to tell
    /// whether a resume came after a round started.
    pub fn resumes(&self) -> u32 {
        self.resumes
    }

    /// Whether a request stamped at `mono` would be past the resume boundary.
    pub const fn fresh(&self, mono: i64) -> bool {
        self.clock.fresh(mono)
    }
}
