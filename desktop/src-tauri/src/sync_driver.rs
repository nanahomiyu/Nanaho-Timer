//! The time-sync driver: a dedicated OS thread owns the core's `SyncEngine`,
//! so no other task can delay a receive stamp.
//!
//! Every sync decision is the engine's (core contracts section 10). This
//! module polls it, runs its sends ([`crate::probe`]), publishes the clock
//! model and reports rounds. A second thread delivers what is published: a
//! window event or a settings write must not hold up the first one.

use std::{
    io::Write as _,
    rc::Rc,
    sync::{
        mpsc::{self, RecvTimeoutError},
        Arc, Mutex, MutexGuard, OnceLock, PoisonError,
    },
    thread,
    time::Duration,
};

use nanaho_core::sync::{
    forced_family, host_name, select_pool_by_tz, Action, ClockModel, Family, RoundReport,
    SyncEngine, WarmCache, HOST_COUNT,
};
use serde_json::{json, Value};
use tauri::{AppHandle, Manager};
use tokio::{
    sync::mpsc::{unbounded_channel, UnboundedReceiver, UnboundedSender},
    task::LocalSet,
    time::timeout,
};

use crate::{
    dto::{
        ClockChange, ClockModelSnapshot, ErrorCode, SettingsSnapshot, SyncKind, SyncRegion,
        SyncStatus,
    },
    events::{self, Push},
    probe::{Dispatch, Network, NetworkEpoch, OsNetwork, Outcome, Prober},
    settings,
    time_source::{until, HostClock, OsClock, SleepWatch},
    zone, HostResult,
};

const NS_PER_MS: i64 = 1_000_000;
const NS_PER_SEC: i64 = 1_000_000_000;
/// The longest wait of the driver. The zone watch wakes it every second, so a
/// suspend is noticed at once.
const MAX_WAIT: Duration = Duration::from_secs(60);
/// The pause after a step that could not read the clock.
const RETRY_WAIT: Duration = Duration::from_secs(1);
/// How often the status is reported again while the setup screen shows it:
/// between rounds the bound grows and the state ages into HOLDOVER.
const STATUS_INTERVAL_NS: i64 = 2 * NS_PER_SEC;
/// A correction at least this large is a discontinuity.
const STEP_NS: i64 = 50 * NS_PER_MS;
/// Messages taken before the engine is polled again.
const BATCH: usize = 64;
/// Name lookups that may block at once.
const LOOKUP_THREADS: usize = 8;
/// How long a caller waits for the driver's answer.
const ANSWER_WAIT: Duration = Duration::from_secs(2);

/// The code the core's `forced_family` takes.
pub const fn region_code(region: SyncRegion) -> &'static str {
    match region {
        SyncRegion::Detect => "detect",
        SyncRegion::Cn => "cn",
        SyncRegion::Hk => "hk",
        SyncRegion::Mo => "mo",
        SyncRegion::Jp => "jp",
        SyncRegion::Tw => "tw",
        SyncRegion::My => "my",
        SyncRegion::Au => "au",
        SyncRegion::Us => "us",
        SyncRegion::Global => "global",
    }
}

// ------------------------------------------------------------- warm cache

/// Where the warm-start clock is kept between runs. The settings store puts
/// one into the app's state (`app.manage(CacheStore { .. })`) before the
/// driver starts. Without one the clock starts cold.
pub struct CacheStore {
    /// What the settings file held at start.
    pub stored: Option<WarmCache>,
    /// Called on the delivery thread, at most every 30 s.
    pub save: SaveCache,
}

pub type SaveCache = Box<dyn Fn(&WarmCache) -> HostResult<()> + Send + Sync>;

fn round3(value: f64) -> f64 {
    // Through text: rounds the exact value, as the files already hold it.
    format!("{value:.3}").parse().unwrap_or(value)
}

/// The `offset_cache` record of the settings file.
pub fn cache_to_json(cache: &WarmCache) -> Value {
    json!({
        "offset_ms": round3(cache.offset_ms),
        "uncertainty_ms": round3(cache.uncertainty_ms),
        "drift_ppm": round3(cache.drift_ppm),
        "wallclock_at_save_utc_ms": cache.saved_wall_ms,
    })
}

/// Reads the record's shape; its bounds and age are checked by the core when
/// it seeds the clock.
pub fn cache_from_json(record: &Value) -> Option<WarmCache> {
    let record = record.as_object()?;
    let number = |key: &str, missing: f64| match record.get(key) {
        None => Some(missing),
        Some(Value::String(text)) => text.trim().parse().ok(),
        Some(value) => value.as_f64(),
    };
    let finite = |key, missing| number(key, missing).filter(|v| v.is_finite());
    let saved_wall_ms = match record.get("wallclock_at_save_utc_ms") {
        Some(Value::Number(n)) if n.is_i64() => n.as_i64()?,
        _ => {
            let saved = finite("wallclock_at_save_utc_ms", 0.0)?.trunc();
            if !(-9.2e18..=9.2e18).contains(&saved) {
                return None;
            }
            saved as i64
        }
    };
    Some(WarmCache {
        offset_ms: finite("offset_ms", 0.0)?,
        uncertainty_ms: finite("uncertainty_ms", 999.0)?,
        drift_ppm: finite("drift_ppm", 0.0)?,
        saved_wall_ms,
    })
}

// -------------------------------------------------------- published clock

#[derive(Clone, Copy)]
struct Published {
    model: ClockModel,
    change: ClockChange,
    calibration_ms: i32,
}

/// The model every reader projects from. The lock is only ever held to copy.
pub struct SharedClock {
    clock: Arc<dyn HostClock>,
    published: Mutex<Published>,
}

impl SharedClock {
    fn lock(&self) -> MutexGuard<'_, Published> {
        self.published
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    /// The clock now, with the calibration of the same moment.
    pub fn capture(&self) -> HostResult<ClockModelSnapshot> {
        let now = *self.lock();
        Ok(ClockModelSnapshot::capture(
            now.model,
            now.change,
            self.clock.mono_ns()?,
            now.calibration_ms,
        ))
    }

    fn publish(&self, model: ClockModel, discontinuity: bool) -> ClockChange {
        let mut now = self.lock();
        now.model = model;
        now.change.model_revision += 1;
        now.change.source_revision += u64::from(discontinuity);
        now.change
    }

    /// `None` when it already had this value.
    pub fn set_calibration(&self, calibration_ms: i32) -> Option<ClockChange> {
        let mut now = self.lock();
        if now.calibration_ms == calibration_ms {
            return None;
        }
        now.calibration_ms = calibration_ms;
        now.change.calibration_revision += 1;
        Some(now.change)
    }
}

/// What the driver reports, in order.
#[derive(Clone, Debug, PartialEq)]
pub enum Report {
    /// The clock moved: the pages take its model again.
    Clock(ClockChange),
    Status(SyncStatus),
    Persist(WarmCache),
}

// ----------------------------------------------------------------- driver

/// The settings the driver starts from.
#[derive(Clone, Debug, Default)]
pub struct Start {
    pub iana: String,
    pub region: SyncRegion,
    pub calibration_ms: i32,
    pub cache: Option<WarmCache>,
}

/// The engine and what is known about its rounds. It does no I/O: the caller
/// runs the sends and brings back their outcomes.
pub struct Driver {
    clock: Arc<dyn HostClock>,
    engine: SyncEngine,
    shared: Arc<SharedClock>,
    network: NetworkEpoch,
    sleep: SleepWatch,
    detected: Family,
    region: SyncRegion,
    family: Family,
    accepted: Vec<String>,
    kind: SyncKind,
    /// The user's last request is answered by the first round that finishes
    /// with an id at least this. A request made while a round runs is not
    /// answered by that round.
    user_round: Option<u64>,
    /// The Re-sync request still waiting for `user_round`.
    asked: Option<u64>,
    /// The one `kind` answers.
    answered: Option<u64>,
    requests: u64,
    /// When the last correction has landed: a round's status still counts it.
    settled_at: Option<i64>,
    /// When the status is due again, while the setup screen shows it.
    status_at: Option<i64>,
    reports: Vec<Report>,
}

impl Driver {
    pub fn new(clock: Arc<dyn HostClock>, start: Start) -> HostResult<Self> {
        let (mono, wall) = (clock.mono_ns()?, clock.wall_ns()?);
        let detected = select_pool_by_tz(&start.iana);
        let forced = forced_family(region_code(start.region));
        let mut engine = SyncEngine::new(mono, wall, detected, forced);
        if let Some(cache) = &start.cache {
            engine.seed(cache, mono, wall);
        }
        let shared = Arc::new(SharedClock {
            clock: Arc::clone(&clock),
            published: Mutex::new(Published {
                model: engine.clock(),
                change: ClockChange::default(),
                calibration_ms: start.calibration_ms,
            }),
        });
        Ok(Driver {
            sleep: SleepWatch::new(&*clock),
            clock,
            engine,
            shared,
            network: NetworkEpoch::default(),
            detected,
            region: start.region,
            family: forced.unwrap_or(detected),
            accepted: Vec::new(),
            kind: SyncKind::Auto,
            user_round: None,
            asked: None,
            answered: None,
            requests: 0,
            settled_at: None,
            status_at: None,
            reports: Vec::new(),
        })
    }

    pub fn shared(&self) -> Arc<SharedClock> {
        Arc::clone(&self.shared)
    }

    pub fn network(&self) -> NetworkEpoch {
        self.network.clone()
    }

    pub fn take_reports(&mut self) -> Vec<Report> {
        std::mem::take(&mut self.reports)
    }

    pub fn status(&self) -> HostResult<SyncStatus> {
        Ok(self.status_of(&self.engine.status(self.clock.mono_ns()?)))
    }

    fn status_of(&self, status: &nanaho_core::sync::Status) -> SyncStatus {
        SyncStatus {
            state: status.state.into(),
            uncertainty_ms: round3(status.uncertainty_ms),
            last_good_sync_age_ms: round3(status.age_ms),
            accepted_servers: self.accepted.clone(),
            provider_family: self.family.name().to_owned(),
            kind: self.kind,
            manual_request_id: self.answered,
        }
    }

    /// The user's Re-sync, or `Busy` while a manual round is queued or runs.
    /// Returns the number its outcome will carry.
    pub fn resync(&mut self) -> HostResult<u64> {
        if self.engine.manual_busy() {
            return Err(ErrorCode::Busy);
        }
        self.engine.request_resync();
        self.expect_user_round();
        self.requests += 1;
        self.asked = Some(self.requests);
        Ok(self.requests)
    }

    /// The user waits for a new round: until it ends, a repeated status must
    /// not show the outcome of the one before.
    fn expect_user_round(&mut self) {
        self.user_round = Some(self.engine.round_id() + 1);
        self.forget_outcome();
    }

    fn forget_outcome(&mut self) {
        self.kind = SyncKind::Auto;
        self.answered = None;
    }

    /// A new Sync Region starts a round against its pool at once.
    pub fn set_region(&mut self, region: SyncRegion) {
        if self.region == region {
            return;
        }
        self.region = region;
        self.engine
            .set_region(self.detected, forced_family(region_code(region)));
        self.network.advance();
        self.expect_user_round();
    }

    /// A new OS time zone only changes the family a cold start uses.
    pub fn set_zone(&mut self, iana: &str) {
        self.detected = select_pool_by_tz(iana);
        self.engine.set_detected(self.detected);
    }

    pub fn watch_status(&mut self, shown: bool) -> HostResult<()> {
        if !shown {
            self.status_at = None;
        } else if self.status_at.is_none() {
            // Due now: what the page last drew may be old.
            self.status_at = Some(self.clock.mono_ns()?);
        }
        Ok(())
    }

    /// Hands a suspend to the engine: HOLDOVER with an honest bound, every
    /// request sent before it refused, and one recovery round.
    pub fn check_resume(&mut self) -> bool {
        let Some(slept) = self.sleep.check(&*self.clock) else {
            return false;
        };
        self.resumed(slept)
    }

    pub fn resumed(&mut self, slept: crate::time_source::Slept) -> bool {
        if !self
            .engine
            .on_resume(slept.slept_ns, slept.mono_counted, slept.at_mono)
        {
            return false;
        }
        self.network.advance();
        // The page reads `kind` before `state`: the outcome of a Re-sync must
        // not stay on screen under HOLDOVER.
        self.forget_outcome();
        let change = self.shared.publish(self.engine.clock(), true);
        self.reports.push(Report::Clock(change));
        let status = self.status_of(&self.engine.status(slept.at_mono));
        self.reports.push(Report::Status(status));
        true
    }

    /// The outcome of one send. A suspend reaches the engine before any reply
    /// that arrived across it.
    pub fn finish(&mut self, outcome: &Outcome) {
        self.check_resume();
        match &outcome.reply {
            Some(r) => {
                self.engine.on_reply(
                    outcome.token,
                    &r.bytes,
                    r.t1_wall,
                    r.t1_mono,
                    r.t4_wall,
                    r.t4_mono,
                );
            }
            None => self.engine.on_no_reply(outcome.token),
        }
    }

    /// Poll the engine until it waits. Returns when to call again, on the
    /// monotonic clock.
    pub fn step(&mut self, mut send: impl FnMut(Dispatch)) -> HostResult<i64> {
        let mut rounds = false;
        let wait = loop {
            self.check_resume();
            let now = self.clock.mono_ns()?;
            match self.engine.poll(now) {
                Action::Send {
                    host,
                    token,
                    timeout_ms,
                } => send(Dispatch {
                    host,
                    token,
                    timeout_ms,
                    poll_mono: now,
                }),
                Action::Done => {
                    if let Some(report) = self.engine.last_report() {
                        self.absorb(&report, now);
                        rounds = true;
                    }
                }
                Action::Wait { until } => break until,
            }
        };

        let now = self.clock.mono_ns()?;
        let mut due = false;
        if self.settled_at.is_some_and(|at| now >= at) {
            self.settled_at = None;
            due = true;
        }
        if self.status_at.is_some_and(|at| now >= at) {
            self.status_at = Some(now.saturating_add(STATUS_INTERVAL_NS));
            due = true;
        }
        if due && !rounds {
            let status = self.status_of(&self.engine.status(now));
            self.reports.push(Report::Status(status));
        }
        Ok([self.settled_at, self.status_at]
            .into_iter()
            .flatten()
            .fold(wait, i64::min))
    }

    fn absorb(&mut self, report: &RoundReport, now: i64) {
        self.forget_outcome();
        self.kind = match self.user_round {
            Some(round) if self.engine.round_id() >= round => {
                self.user_round = None;
                self.answered = self.asked.take();
                // The round's own result: a round that kept no server failed,
                // even while the clock a previous round set still reads GREEN.
                if report.accepted > 0 {
                    SyncKind::Manual
                } else {
                    SyncKind::ManualFailed
                }
            }
            _ => SyncKind::Auto,
        };
        self.family = report.family;
        self.accepted = (0..HOST_COUNT as u8)
            .filter(|host| report.kept_mask & (1 << host) != 0)
            .map(|host| host_name(host).to_owned())
            .collect();
        // A round that kept a server applied an observation. The pages take
        // the new model before they draw the round's status.
        if report.accepted > 0 {
            let model = self.engine.clock();
            let before = self.shared.lock().model.utc_ns(now);
            let stepped = model.utc_ns(now).saturating_sub(before).saturating_abs() >= STEP_NS;
            let change = self.shared.publish(model, stepped);
            self.reports.push(Report::Clock(change));
            self.settled_at =
                (model.slew_end > now).then(|| model.slew_end.saturating_add(NS_PER_MS));
        }
        let status = self.status_of(&report.status);
        self.reports.push(Report::Status(status));
        // Last: writing the file takes longer than the pages should wait.
        if let (true, Ok(wall)) = (report.persist, self.clock.wall_ns()) {
            let cache = self.engine.snapshot(now, wall);
            self.reports.extend(cache.map(Report::Persist));
        }
    }
}

// ----------------------------------------------------------------- thread

enum Message {
    Finished(Outcome),
    Resync(mpsc::Sender<HostResult<u64>>),
    Status(mpsc::Sender<HostResult<SyncStatus>>),
    Region(SyncRegion),
    Zone(String),
    WatchStatus(bool),
    /// Look for a suspend.
    Wake,
    Stop,
}

/// The running driver thread.
pub struct Handle {
    shared: Arc<SharedClock>,
    messages: UnboundedSender<Message>,
    /// Ends when both threads have.
    stopped: Mutex<mpsc::Receiver<()>>,
    reports: Mutex<Option<mpsc::Sender<Report>>>,
}

impl Handle {
    /// Start both threads. `deliver` runs on the second one.
    pub fn spawn<N>(
        driver: Driver,
        network: N,
        deliver: impl FnMut(Report) + Send + 'static,
    ) -> HostResult<Handle>
    where
        N: Network + Send + 'static,
    {
        let shared = driver.shared();
        let (messages, inbox) = unbounded_channel();
        let (reports, delivery) = mpsc::channel();
        let (running, stopped) = mpsc::channel::<()>();

        let delivering = running.clone();
        thread::Builder::new()
            .name("nanaho-reports".to_owned())
            .spawn(move || {
                // Whatever `deliver` closes over must drop before `_running`
                // disconnects, or `Handle::stop` returns while those captures
                // are still held. Locals drop in reverse of declaration, so
                // `_running` goes first here and `deliver` after the iter.
                let _running = delivering;
                let mut deliver = deliver;
                delivery.into_iter().for_each(&mut deliver);
                drop(deliver);
            })
            .map_err(|_| ErrorCode::Internal)?;

        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .max_blocking_threads(LOOKUP_THREADS)
            .build()
            .map_err(|_| ErrorCode::Internal)?;
        let (outcomes, out) = (messages.clone(), reports.clone());
        thread::Builder::new()
            .name("nanaho-sync".to_owned())
            .spawn(move || {
                let _running = running;
                let runtime = runtime;
                let tasks = LocalSet::new();
                tasks.block_on(&runtime, run(driver, network, inbox, outcomes, out));
                // Cancels the exchanges. A lookup that still blocks is left
                // to end by itself.
                drop(tasks);
                runtime.shutdown_background();
            })
            .map_err(|_| ErrorCode::Internal)?;
        Ok(Handle {
            shared,
            messages,
            stopped: Mutex::new(stopped),
            reports: Mutex::new(Some(reports)),
        })
    }

    pub fn clock(&self) -> HostResult<ClockModelSnapshot> {
        self.shared.capture()
    }

    fn tell(&self, message: Message) {
        // Fails only once the driver has stopped.
        let _ = self.messages.send(message);
    }

    fn ask<T>(
        &self,
        message: impl FnOnce(mpsc::Sender<HostResult<T>>) -> Message,
    ) -> HostResult<T> {
        let (answer, wait) = mpsc::channel();
        self.tell(message(answer));
        wait.recv_timeout(ANSWER_WAIT)
            .unwrap_or(Err(ErrorCode::NotReady))
    }

    pub fn status(&self) -> HostResult<SyncStatus> {
        self.ask(Message::Status)
    }

    pub fn resync(&self) -> HostResult<u64> {
        self.ask(Message::Resync)
    }

    pub fn set_region(&self, region: SyncRegion) {
        self.tell(Message::Region(region));
    }

    pub fn set_zone(&self, iana: &str) {
        self.tell(Message::Zone(iana.to_owned()));
    }

    pub fn watch_status(&self, shown: bool) {
        self.tell(Message::WatchStatus(shown));
    }

    pub fn wake(&self) {
        self.tell(Message::Wake);
    }

    pub fn set_calibration(&self, calibration_ms: i32) {
        // Not through the mailbox: a read right after this has the new value.
        let Some(change) = self.shared.set_calibration(calibration_ms) else {
            return;
        };
        let reports = self.reports.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(reports) = &*reports {
            let _ = reports.send(Report::Clock(change));
        }
    }

    /// Cancel the exchanges and wait until the last report is delivered.
    pub fn stop(&self) {
        self.tell(Message::Stop);
        drop(
            self.reports
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .take(),
        );
        let stopped = self.stopped.lock().unwrap_or_else(PoisonError::into_inner);
        if stopped.recv_timeout(ANSWER_WAIT) == Err(RecvTimeoutError::Timeout) {
            eprintln!("sync: the driver did not stop in time");
        }
    }
}

async fn run<N: Network + 'static>(
    mut driver: Driver,
    network: N,
    mut inbox: UnboundedReceiver<Message>,
    outcomes: UnboundedSender<Message>,
    reports: mpsc::Sender<Report>,
) {
    let clock = Arc::clone(&driver.clock);
    let prober = Rc::new(Prober::new(network, Arc::clone(&clock), driver.network()));
    let dispatch = |send: Dispatch| {
        let (prober, outcomes) = (Rc::clone(&prober), outcomes.clone());
        tokio::task::spawn_local(async move {
            let outcome = prober.probe(send).await;
            let _ = outcomes.send(Message::Finished(outcome));
        });
    };
    loop {
        let wait = match driver.step(dispatch).and_then(|at| {
            let now = clock.mono_ns()?;
            Ok(until(at, now).min(MAX_WAIT))
        }) {
            Ok(wait) => wait,
            Err(error) => {
                eprintln!("sync: {error}, trying again");
                RETRY_WAIT
            }
        };
        for report in driver.take_reports() {
            let _ = reports.send(report);
        }
        let mut next = match timeout(wait, inbox.recv()).await {
            Err(_) => continue,
            Ok(None) => return,
            Ok(message) => message,
        };
        let mut taken = 0;
        while let Some(message) = next {
            if !handle(&mut driver, message) {
                return;
            }
            taken += 1;
            next = (taken < BATCH).then(|| inbox.try_recv().ok()).flatten();
        }
    }
}

/// False when the driver should end.
fn handle(driver: &mut Driver, message: Message) -> bool {
    match message {
        Message::Finished(outcome) => driver.finish(&outcome),
        // The caller may have given up waiting.
        Message::Resync(answer) => {
            let _ = answer.send(driver.resync());
        }
        Message::Status(answer) => {
            let _ = answer.send(driver.status());
        }
        Message::Region(region) => driver.set_region(region),
        Message::Zone(iana) => driver.set_zone(&iana),
        Message::WatchStatus(shown) => {
            if let Err(error) = driver.watch_status(shown) {
                eprintln!("sync: {error}, status not watched");
            }
        }
        // The next step checks.
        Message::Wake => {}
        Message::Stop => return false,
    }
    true
}

// ------------------------------------------------------------------- port

const QA_STDIO_INTERVAL: Duration = Duration::from_millis(250);

pub(crate) fn qa_stdio_enabled() -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| std::env::var_os("NANAHO_QA_STDIO").is_some_and(|v| v == "1"))
}

/// Write a diagnostic line only with `NANAHO_QA_STDIO=1`. Ignore write
/// errors so closing the stdout reader cannot stop the timer.
pub(crate) fn emit_qa(line: &str) {
    if qa_stdio_enabled() {
        let mut out = std::io::stdout().lock();
        let _ = writeln!(out, "{line}").and_then(|()| out.flush());
    }
}

fn emit_qa_sync(status: &SyncStatus) {
    if let (Ok(wall), Ok(json)) = (OsClock.wall_ns(), serde_json::to_string(status)) {
        println!("SYNC {wall} {json}");
        let _ = std::io::stdout().flush();
    }
}

fn emit_qa_clock(app: &AppHandle) {
    let Ok(before) = OsClock.wall_ns() else {
        return;
    };
    let Ok(clock) = clock(app) else {
        return;
    };
    let utc = clock.model().utc_ns(clock.mono_ns);
    let Ok(after) = OsClock.wall_ns() else {
        return;
    };
    println!("CLOCK {before} {utc} {after}");
    if let Ok(status) = status(app) {
        emit_qa_sync(&status);
    } else {
        let _ = std::io::stdout().flush();
    }
}

struct QaStdioStop(Mutex<Option<mpsc::Sender<()>>>);

pub fn init(app: &AppHandle) -> HostResult<()> {
    let settings = settings::stored(app)?;
    let cache = app
        .try_state::<CacheStore>()
        .map_or(settings.offset_cache, |s| s.stored);
    let start = Start {
        iana: zone::current(app)?.zone.iana.clone(),
        region: settings.sync_region,
        calibration_ms: settings.calibration_ms,
        cache,
    };
    let driver = Driver::new(Arc::new(OsClock), start)?;
    let target = app.clone();
    let handle = Handle::spawn(driver, OsNetwork, move |report| {
        if let Err(error) = deliver(&target, report) {
            eprintln!("sync: report not delivered: {error}");
        }
    })?;
    app.manage(handle);
    if qa_stdio_enabled() {
        let (stop, stopped) = mpsc::channel();
        app.manage(QaStdioStop(Mutex::new(Some(stop))));
        let target = app.clone();
        let _ = thread::Builder::new()
            .name("nanaho-qa-stdio".to_owned())
            .spawn(move || {
                while stopped.recv_timeout(QA_STDIO_INTERVAL) == Err(RecvTimeoutError::Timeout) {
                    emit_qa_clock(&target);
                }
            });
    }
    Ok(())
}

fn deliver(app: &AppHandle, report: Report) -> HostResult<()> {
    match report {
        Report::Clock(change) => events::push(app, Push::ClockChanged(change)),
        Report::Status(status) => {
            if qa_stdio_enabled() {
                emit_qa_sync(&status);
            }
            events::push(app, Push::SyncStatus(status))
        }
        // The next eligible round writes again after a failure.
        Report::Persist(cache) => match app.try_state::<CacheStore>() {
            Some(store) => (store.save)(&cache),
            None => settings::save_offset_cache(app, cache),
        },
    }
}

fn with<T>(app: &AppHandle, f: impl FnOnce(&Handle) -> HostResult<T>) -> HostResult<T> {
    let handle = app.try_state::<Handle>().ok_or(ErrorCode::NotReady)?;
    f(&handle)
}

/// Cancel pending exchanges and wait for the driver thread.
pub fn shutdown(app: &AppHandle) {
    if let Some(qa) = app.try_state::<QaStdioStop>() {
        qa.0.lock().unwrap_or_else(PoisonError::into_inner).take();
    }
    zone::stop(app);
    if let Some(handle) = app.try_state::<Handle>() {
        handle.stop();
    }
}

/// The disciplined clock now, captured with its calibration.
pub fn clock(app: &AppHandle) -> HostResult<ClockModelSnapshot> {
    with(app, Handle::clock)
}

pub fn status(app: &AppHandle) -> HostResult<SyncStatus> {
    with(app, Handle::status)
}

/// Start a manual round, or `Busy` while one runs. Its number comes back in
/// the status that reports its outcome.
pub fn request_resync(app: &AppHandle) -> HostResult<u64> {
    with(app, Handle::resync)
}

/// The settings store calls this after every stored edit: a changed Sync
/// Region starts a round, a changed calibration reaches every window.
pub fn settings_changed(app: &AppHandle, settings: &SettingsSnapshot) -> HostResult<()> {
    with(app, |handle| {
        handle.set_region(settings.sync_region);
        handle.set_calibration(settings.calibration_ms);
        Ok(())
    })
}

/// Report the status every 2 s while the setup screen shows it.
pub fn watch_status(app: &AppHandle, shown: bool) -> HostResult<()> {
    with(app, |handle| {
        handle.watch_status(shown);
        Ok(())
    })
}

/// Look for a suspend now (the OS reported a resume, or a second passed).
pub fn wake(app: &AppHandle) {
    if let Some(handle) = app.try_state::<Handle>() {
        handle.wake();
    }
}

/// The OS time zone is another one now.
pub fn zone_changed(app: &AppHandle, iana: &str) {
    if let Some(handle) = app.try_state::<Handle>() {
        handle.set_zone(iana);
    }
}
