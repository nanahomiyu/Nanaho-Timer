//! Time sync (spec `docs/core-contracts.md` section 10): NTP codec, sample
//! filter, disciplined clock and the sans-IO sync policy.

pub mod clock;
pub mod engine;
pub mod filter;
pub mod packet;
pub mod pools;
pub mod watch;

pub use clock::{
    before_resume, sqrt, ClockModel, Discipline, RoundClock, State, Status, WarmCache,
    RESUME_MIN_NS, ROUND_SPAN_NS,
};
pub use engine::{
    ladder_ms, Action, ReplyOutcome, RoundKind, RoundReport, SyncEngine, LATE_SEND_NS,
    MIN_CONSENSUS_SERVERS,
};
pub use filter::{filter_round, Observation, Sample};
pub use packet::{
    decode_timestamp, encode_timestamp, offset_delay_ns, parse_reply, request_packet, Parsed,
    Reject, Reply,
};
pub use pools::{forced_family, host_name, select_pool_by_tz, Family, HOSTS, HOST_COUNT};
pub use watch::{BrowserClock, SuspendWatch, Wake, HEARTBEAT_NS, LATE_HEARTBEAT_NS};
