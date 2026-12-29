//! The operating system's clocks. Everything that stamps or projects time
//! reads the same monotonic source.

use std::time::Duration;

use nanaho_core::sync::clock::RESUME_MIN_NS;

use crate::{dto::ErrorCode, HostResult};

pub trait HostClock: Send + Sync {
    /// Monotonic ns that keep counting while the device sleeps.
    fn mono_ns(&self) -> HostResult<i64>;
    /// The system wall clock, Unix ns.
    fn wall_ns(&self) -> HostResult<i64>;
    /// Monotonic ns that stop while the device sleeps.
    fn awake_ns(&self) -> HostResult<i64>;
}

/// The clocks of the running system.
#[derive(Clone, Copy, Debug, Default)]
pub struct OsClock;

impl HostClock for OsClock {
    fn mono_ns(&self) -> HostResult<i64> {
        os::mono_ns().ok_or(ErrorCode::ClockUnavailable)
    }

    fn wall_ns(&self) -> HostResult<i64> {
        os::wall_ns().ok_or(ErrorCode::ClockUnavailable)
    }

    fn awake_ns(&self) -> HostResult<i64> {
        os::awake_ns().ok_or(ErrorCode::ClockUnavailable)
    }
}

/// `CLOCK_BOOTTIME` counts sleep, `CLOCK_MONOTONIC` does not.
#[cfg(target_os = "linux")]
mod os {
    fn read(id: libc::clockid_t) -> Option<i64> {
        let mut ts = libc::timespec {
            tv_sec: 0,
            tv_nsec: 0,
        };
        // SAFETY: `ts` is a valid timespec for the call to fill.
        if unsafe { libc::clock_gettime(id, &mut ts) } != 0 {
            return None;
        }
        ts.tv_sec
            .checked_mul(1_000_000_000)?
            .checked_add(ts.tv_nsec)
    }

    pub fn mono_ns() -> Option<i64> {
        read(libc::CLOCK_BOOTTIME)
    }

    pub fn wall_ns() -> Option<i64> {
        read(libc::CLOCK_REALTIME)
    }

    pub fn awake_ns() -> Option<i64> {
        read(libc::CLOCK_MONOTONIC)
    }
}

/// The performance counter counts sleep, the unbiased interrupt time does not.
#[cfg(target_os = "windows")]
mod os {
    use std::sync::OnceLock;

    use windows_sys::Win32::{
        Foundation::FILETIME,
        System::{
            Performance::{QueryPerformanceCounter, QueryPerformanceFrequency},
            SystemInformation::GetSystemTimePreciseAsFileTime,
            WindowsProgramming::QueryUnbiasedInterruptTime,
        },
    };

    /// 1601-01-01 to 1970-01-01 in 100 ns units.
    const UNIX_EPOCH_100NS: i64 = 116_444_736_000_000_000;

    /// Counts per second, fixed at boot.
    fn frequency() -> Option<i64> {
        static FREQUENCY: OnceLock<Option<i64>> = OnceLock::new();
        *FREQUENCY.get_or_init(|| {
            let mut hz = 0;
            // SAFETY: `hz` is a valid out pointer.
            let ok = unsafe { QueryPerformanceFrequency(&mut hz) };
            (ok != 0 && hz > 0).then_some(hz)
        })
    }

    pub fn mono_ns() -> Option<i64> {
        let hz = frequency()?;
        let mut count = 0;
        // SAFETY: `count` is a valid out pointer.
        if unsafe { QueryPerformanceCounter(&mut count) } == 0 {
            return None;
        }
        // count * 1e9 passes i64 within minutes at 10 MHz.
        i64::try_from(i128::from(count) * 1_000_000_000 / i128::from(hz)).ok()
    }

    pub fn wall_ns() -> Option<i64> {
        let mut time = FILETIME {
            dwLowDateTime: 0,
            dwHighDateTime: 0,
        };
        // SAFETY: `time` is a valid out pointer.
        unsafe { GetSystemTimePreciseAsFileTime(&mut time) };
        let ticks = (i64::from(time.dwHighDateTime) << 32) | i64::from(time.dwLowDateTime);
        ticks.checked_sub(UNIX_EPOCH_100NS)?.checked_mul(100)
    }

    pub fn awake_ns() -> Option<i64> {
        let mut ticks = 0_u64;
        // SAFETY: `ticks` is a valid out pointer.
        if unsafe { QueryUnbiasedInterruptTime(&mut ticks) } == 0 {
            return None;
        }
        i64::try_from(ticks).ok()?.checked_mul(100)
    }
}

/// On macOS `CLOCK_MONOTONIC_RAW` (mach_continuous_time) counts sleep.
/// `CLOCK_UPTIME_RAW` (mach_absolute_time) counts only awake time.
#[cfg(target_os = "macos")]
mod os {
    const CLOCK_REALTIME: u32 = 0;
    const CLOCK_MONOTONIC_RAW: u32 = 4;
    const CLOCK_UPTIME_RAW: u32 = 8;

    extern "C" {
        fn clock_gettime_nsec_np(clock_id: u32) -> u64;
    }

    /// The call answers 0 on failure.
    fn read(id: u32) -> Option<i64> {
        // SAFETY: takes a clock id by value and touches no memory of ours.
        let ns = unsafe { clock_gettime_nsec_np(id) };
        i64::try_from(ns).ok().filter(|ns| *ns > 0)
    }

    pub fn mono_ns() -> Option<i64> {
        read(CLOCK_MONOTONIC_RAW)
    }

    pub fn wall_ns() -> Option<i64> {
        read(CLOCK_REALTIME)
    }

    pub fn awake_ns() -> Option<i64> {
        read(CLOCK_UPTIME_RAW)
    }
}

#[cfg(not(any(target_os = "linux", target_os = "windows", target_os = "macos")))]
mod os {
    pub fn mono_ns() -> Option<i64> {
        None
    }

    pub fn wall_ns() -> Option<i64> {
        None
    }

    pub fn awake_ns() -> Option<i64> {
        None
    }
}

/// Time left until `deadline`, both on the host's monotonic clock. A deadline
/// there is not a Tokio instant: re-read the clock after every wait.
pub fn until(deadline: i64, now: i64) -> Duration {
    Duration::from_nanos(u64::try_from(deadline.saturating_sub(now)).unwrap_or(0))
}

/// One check's reads must land within this span of each other, else they are
/// read again: a scheduler stall between two reads would skew the pair by its
/// own length.
const READ_SPAN_NS: i64 = 50_000_000;
const READ_TRIES: usize = 3;

/// A suspend found by [`SleepWatch::check`].
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Slept {
    pub slept_ns: i64,
    /// Whether the monotonic clock kept counting through it.
    pub mono_counted: bool,
    /// The monotonic clock at the check: the resume boundary.
    pub at_mono: i64,
}

/// Detects a device suspend between two checks (core contracts 10.1).
///
/// With a clock that stops in sleep, the sleep is the monotonic clock's lead
/// over it and the wall clock is never consulted, so an edit of the wall clock
/// is not a suspend. Without one, a sleep the monotonic clock did not count
/// shows as the wall clock outrunning it.
#[derive(Clone, Debug)]
pub struct SleepWatch {
    has_awake: bool,
    last: Option<(i64, i64)>,
}

impl SleepWatch {
    pub fn new(clock: &dyn HostClock) -> Self {
        SleepWatch {
            has_awake: clock.awake_ns().is_ok(),
            last: None,
        }
    }

    /// `(mono, reference)`, or `None` when a read failed or every try
    /// straddled a stall.
    fn read(&self, clock: &dyn HostClock) -> Option<(i64, i64)> {
        for _ in 0..READ_TRIES {
            let (pair, span) = if self.has_awake {
                let awake = clock.awake_ns().ok()?;
                let mono = clock.mono_ns().ok()?;
                let after = clock.awake_ns().ok()?;
                ((mono, awake), after.saturating_sub(awake))
            } else {
                let mono = clock.mono_ns().ok()?;
                let wall = clock.wall_ns().ok()?;
                let after = clock.mono_ns().ok()?;
                ((mono, wall), after.saturating_sub(mono))
            };
            if span <= READ_SPAN_NS {
                return Some(pair);
            }
        }
        None
    }

    /// Reports each suspend of at least a second once. A check that could not
    /// read the clocks leaves the baseline for the next one.
    pub fn check(&mut self, clock: &dyn HostClock) -> Option<Slept> {
        let now = self.read(clock)?;
        let last = self.last.replace(now)?;
        let mono = now.0.saturating_sub(last.0);
        let reference = now.1.saturating_sub(last.1);
        let slept_ns = if self.has_awake {
            mono.saturating_sub(reference)
        } else {
            reference.saturating_sub(mono)
        };
        (slept_ns >= RESUME_MIN_NS).then_some(Slept {
            slept_ns,
            mono_counted: self.has_awake,
            at_mono: now.0,
        })
    }
}
