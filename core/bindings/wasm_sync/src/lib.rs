//! Browser HTTPS time sync via `nanaho_core::sync` (`docs/core-contracts.md`
//! section 10.9). Keeping this binding separate from `nanaho_wasm` avoids
//! bundling a second sync engine on desktop, where the Rust host runs it.
//!
//! Instants cross as `i64` nanoseconds (JS `BigInt`): wall-clock ns near
//! 1.8e18 are beyond an f64, and the golden vectors replay bit for bit.

use nanaho_core::sync as sy;
use wasm_bindgen::prelude::*;

/// Index of `name` in the core's host table, 255 when absent (the id the other
/// hosts' vector replays use for names outside the table).
#[wasm_bindgen(js_name = hostId)]
pub fn host_id(name: &str) -> u8 {
    sy::HOSTS
        .iter()
        .position(|h| *h == name)
        .and_then(|i| u8::try_from(i).ok())
        .unwrap_or(u8::MAX)
}

/// Cold-start pool family of an IANA zone (`auto`, `cn`, `hk`, ...).
#[wasm_bindgen(js_name = selectPoolByTz)]
pub fn select_pool_by_tz(tz: &str) -> String {
    sy::select_pool_by_tz(tz).name().into()
}

fn status_vec(s: &sy::Status) -> Vec<f64> {
    vec![
        f64::from(s.state as u8),
        s.uncertainty_ms,
        s.network_bound_ms,
        s.drift_bound_ms,
        s.drift_ppm,
        s.age_ms,
        s.last_offset_ms,
    ]
}

/// The browser's disciplined clock (`BrowserClock`: a `RoundClock` behind the
/// core's suspend watch). Every live entry point takes the page's
/// current reading (`wall`: `Date.now()` in ns, `mono`: `performance.now()`
/// in ns, `visible`) and runs the watch first, so a resume is reported and
/// its boundary set before the exchange or round end that follows it.
#[wasm_bindgen]
pub struct SyncClock {
    inner: sy::BrowserClock,
}

#[wasm_bindgen]
impl SyncClock {
    /// Unsynced, reading the host wall clock `wall` at monotonic `mono`.
    #[wasm_bindgen(constructor)]
    pub fn new(mono: i64, wall: i64, visible: bool) -> Self {
        SyncClock {
            inner: sy::BrowserClock::new(mono, wall, visible),
        }
    }

    /// A page event at `(wall, mono)`: 0 any reading (a round about to
    /// start, a status read), 1 the heartbeat, 2 a visibility change. True
    /// when it showed a resume (HOLDOVER now; the round in progress lost its
    /// samples).
    pub fn observe(&mut self, event: u8, wall: i64, mono: i64, visible: bool) -> bool {
        let ev = match event {
            1 => sy::watch::Event::Heartbeat,
            2 => sy::watch::Event::Visibility,
            _ => sy::watch::Event::Check,
        };
        self.inner.observe(ev, wall, mono, visible)
    }

    /// One exchange of authority `host`, handed over at `(now_wall,
    /// now_mono)`: the watch runs first. `server_ms` (the server's epoch ms)
    /// and `dwell_ms` (how long after it the reply left) are the answer's own
    /// numbers, unchecked. False when dropped (a server time or dwell that
    /// cannot be, round trip over 200 ms, the round is full, stamped at or
    /// before the resume boundary, or stamps out of order).
    #[wasm_bindgen(js_name = addExchange)]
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
        self.inner.add_exchange(
            host, t1_wall, t1_mono, server_ms, dwell_ms, t4_mono, now_wall, now_mono, visible,
        )
    }

    /// Filters the round and applies it after the watch ran:
    /// `[applied, accepted]` (0/1, count).
    #[wasm_bindgen(js_name = endRound)]
    pub fn end_round(&mut self, now_wall: i64, now_mono: i64, visible: bool) -> Vec<u8> {
        let (applied, accepted) = self.inner.end_round(now_wall, now_mono, visible);
        vec![u8::from(applied), accepted]
    }

    /// Resumes reported so far (a host compares counts across a round).
    pub fn resumes(&self) -> u32 {
        self.inner.resumes()
    }

    /// Whether a request stamped at `mono` is past the resume boundary.
    pub fn fresh(&self, mono: i64) -> bool {
        self.inner.fresh(mono)
    }

    /// Golden-vector replay only (the host replay of `sync.json`): the raw
    /// `RoundClock::add_exchange`, without the watch. The page never calls it.
    #[wasm_bindgen(js_name = replayExchange)]
    #[allow(clippy::too_many_arguments)]
    pub fn replay_exchange(
        &mut self,
        host: u8,
        t1_wall: i64,
        t1_mono: i64,
        t2: i64,
        t3: i64,
        t4_wall: i64,
        t4_mono: i64,
    ) -> bool {
        self.inner
            .clock
            .add_exchange(host, t1_wall, t1_mono, t2, t3, t4_wall, t4_mono)
    }

    /// Golden-vector replay only: the raw `RoundClock::end_round`.
    #[wasm_bindgen(js_name = replayEndRound)]
    pub fn replay_end_round(&mut self) -> Vec<u8> {
        let (applied, accepted) = self.inner.clock.end_round();
        vec![u8::from(applied), accepted]
    }

    /// Golden-vector replay only: the raw `RoundClock::on_resume`.
    #[wasm_bindgen(js_name = replayResume)]
    pub fn replay_resume(&mut self, slept_ns: i64, mono_counted: bool, at_mono: i64) -> bool {
        self.inner.clock.on_resume(slept_ns, mono_counted, at_mono)
    }

    /// Seeds from a warm-start cache. Returns false for an unusable cache.
    pub fn seed(
        &mut self,
        offset_ms: f64,
        uncertainty_ms: f64,
        drift_ppm: f64,
        saved_wall_ms: i64,
        mono: i64,
        wall: i64,
    ) -> bool {
        let cache = sy::WarmCache {
            offset_ms,
            uncertainty_ms,
            drift_ppm,
            saved_wall_ms,
        };
        self.inner.clock.discipline.seed(&cache, mono, wall)
    }

    /// `[offset_ms, uncertainty_ms, drift_ppm, saved_wall_ms]` to persist, or
    /// `undefined` before any observation.
    pub fn snapshot(&self, mono: i64, wall: i64) -> Option<Vec<f64>> {
        self.inner.clock.discipline.snapshot(mono, wall).map(|c| {
            #[allow(clippy::cast_precision_loss)]
            let saved = c.saved_wall_ms as f64;
            vec![c.offset_ms, c.uncertainty_ms, c.drift_ppm, saved]
        })
    }

    /// Disciplined UTC ns at monotonic `mono`.
    #[wasm_bindgen(js_name = utcNs)]
    pub fn utc_ns(&self, mono: i64) -> i64 {
        self.inner.clock.discipline.model.utc_ns(mono)
    }

    /// `[state, uncertainty_ms, network_bound_ms, drift_bound_ms, drift_ppm,
    /// age_ms, last_offset_ms]`; state 0 UNSYNCED, 1 HOLDOVER, 2 GREEN,
    /// 3 YELLOW, 4 RED.
    pub fn status(&self, mono: i64) -> Vec<f64> {
        status_vec(&self.inner.clock.discipline.status(mono))
    }

    /// Delay from `mono` until the next steady round (15 / 30 / 57 s ladder
    /// from the last observation), in ms. Use settled status because a local
    /// slew says nothing about network uncertainty.
    #[wasm_bindgen(js_name = ladderMs)]
    pub fn ladder_ms(&self, mono: i64) -> f64 {
        #[allow(clippy::cast_precision_loss)]
        let ms = self.inner.clock.ladder_ms(mono) as f64;
        ms
    }
}
