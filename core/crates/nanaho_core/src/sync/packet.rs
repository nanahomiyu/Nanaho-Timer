//! NTP packet codec (spec section 10.2). Untrusted bytes in, a typed result out;
//! nothing here can panic on any input.

/// Seconds from 1900-01-01 (NTP epoch) to 1970-01-01 (Unix epoch).
pub const NTP_UNIX_DELTA_S: i64 = 2_208_988_800;
/// Size of an NTP header without extension fields.
pub const NTP_PACKET_LEN: usize = 48;
/// Samples whose round-trip delay exceeds this are dropped.
pub const HARD_MAX_DELAY_NS: i64 = 200_000_000;
const NS_PER_S: i64 = 1_000_000_000;
const ERA_S: i64 = 1 << 32;

/// Why a reply was rejected (spec order).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Reject {
    Short = 1,
    Origin = 2,
    Mode = 3,
    Version = 4,
    Kod = 5,
    Unsynchronized = 6,
    Stratum = 7,
    ZeroTimestamp = 8,
    Order = 9,
}

impl Reject {
    /// Stable lowercase name used by the vectors and the hosts' logs.
    pub const fn name(self) -> &'static str {
        match self {
            Reject::Short => "short",
            Reject::Origin => "origin",
            Reject::Mode => "mode",
            Reject::Version => "version",
            Reject::Kod => "kod",
            Reject::Unsynchronized => "unsynchronized",
            Reject::Stratum => "stratum",
            Reject::ZeroTimestamp => "zero_timestamp",
            Reject::Order => "order",
        }
    }
}

/// A validated server reply: receive (t2) and transmit (t3) as Unix ns, plus the
/// header fields the policy may use.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Reply {
    pub t2_ns: i64,
    pub t3_ns: i64,
    pub stratum: u8,
    pub leap: u8,
}

/// Outcome of [`parse_reply`].
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Parsed {
    Ok(Reply),
    /// Kiss-o'-Death with its 4-byte ASCII code.
    Kiss([u8; 4]),
    Rejected(Reject),
}

/// NTP 64-bit timestamp (seconds modulo 2^32, fraction) of a Unix ns instant.
pub fn encode_timestamp(unix_ns: i64) -> [u8; 8] {
    let secs = unix_ns
        .div_euclid(NS_PER_S)
        .saturating_add(NTP_UNIX_DELTA_S);
    let nanos = unix_ns.rem_euclid(NS_PER_S);
    // nanos < 1e9, so nanos << 32 < 2^62: no overflow.
    let frac = nanos.saturating_mul(1 << 32) / NS_PER_S;
    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
    let s = (secs.rem_euclid(ERA_S)) as u32;
    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
    let f = frac as u32;
    let mut out = [0_u8; 8];
    let (hi, lo) = out.split_at_mut(4);
    hi.copy_from_slice(&s.to_be_bytes());
    lo.copy_from_slice(&f.to_be_bytes());
    out
}

/// Unix ns of an NTP timestamp, in the 2^32 s era nearest to `near_ns`.
pub fn decode_timestamp(raw: [u8; 8], near_ns: i64) -> i64 {
    let [a, b, c, d, e, f, g, h] = raw;
    let secs = i64::from(u32::from_be_bytes([a, b, c, d]));
    let frac = i64::from(u32::from_be_bytes([e, f, g, h]));
    let nanos = frac.saturating_mul(NS_PER_S) >> 32;
    // Era of `near` in NTP seconds, then pick the candidate closest to it.
    let near_ntp_s = near_ns
        .div_euclid(NS_PER_S)
        .saturating_add(NTP_UNIX_DELTA_S);
    let base = near_ntp_s.div_euclid(ERA_S).saturating_mul(ERA_S);
    let mut best = base.saturating_add(secs);
    for cand in [best.saturating_sub(ERA_S), best.saturating_add(ERA_S)] {
        if cand.abs_diff(near_ntp_s) < best.abs_diff(near_ntp_s) {
            best = cand;
        }
    }
    best.saturating_sub(NTP_UNIX_DELTA_S)
        .saturating_mul(NS_PER_S)
        .saturating_add(nanos)
}

/// The client request sent at `t1_wall_ns`: LI 0, version 4, mode 3, transmit = t1.
pub fn request_packet(t1_wall_ns: i64) -> [u8; NTP_PACKET_LEN] {
    let mut p = [0_u8; NTP_PACKET_LEN];
    if let Some(first) = p.first_mut() {
        *first = 0x23;
    }
    if let Some(tx) = p.get_mut(40..48) {
        tx.copy_from_slice(&encode_timestamp(t1_wall_ns));
    }
    p
}

fn field(bytes: &[u8], at: usize) -> [u8; 8] {
    let mut out = [0_u8; 8];
    if let Some(src) = bytes.get(at..at.saturating_add(8)) {
        out.copy_from_slice(src);
    }
    out
}

/// Validates a reply to the request sent at `t1_wall_ns` (spec 10.2 order).
pub fn parse_reply(bytes: &[u8], t1_wall_ns: i64) -> Parsed {
    let (Some(&b0), Some(&stratum)) = (bytes.first(), bytes.get(1)) else {
        return Parsed::Rejected(Reject::Short);
    };
    if bytes.len() < NTP_PACKET_LEN {
        return Parsed::Rejected(Reject::Short);
    }
    if field(bytes, 24) != encode_timestamp(t1_wall_ns) {
        return Parsed::Rejected(Reject::Origin);
    }
    if b0 & 0x07 != 4 {
        return Parsed::Rejected(Reject::Mode);
    }
    let version = (b0 >> 3) & 0x07;
    if version != 3 && version != 4 {
        return Parsed::Rejected(Reject::Version);
    }
    if stratum == 0 {
        let mut code = [0_u8; 4];
        if let Some(src) = bytes.get(12..16) {
            code.copy_from_slice(src);
        }
        return Parsed::Kiss(code);
    }
    let leap = b0 >> 6;
    if leap == 3 {
        return Parsed::Rejected(Reject::Unsynchronized);
    }
    if stratum > 15 {
        return Parsed::Rejected(Reject::Stratum);
    }
    let (rx, tx) = (field(bytes, 32), field(bytes, 40));
    if rx == [0; 8] || tx == [0; 8] {
        return Parsed::Rejected(Reject::ZeroTimestamp);
    }
    let t2_ns = decode_timestamp(rx, t1_wall_ns);
    let t3_ns = decode_timestamp(tx, t1_wall_ns);
    if t3_ns < t2_ns {
        return Parsed::Rejected(Reject::Order);
    }
    Parsed::Ok(Reply {
        t2_ns,
        t3_ns,
        stratum,
        leap,
    })
}

/// `(offset_ns, delay_ns)`: offset `((t2 - t1) + (t3 - t4)) / 2` (floored),
/// delay `max((t4 - t1) - (t3 - t2), 0)`. Each half is halved before the sum,
/// which can be past i64 while the offset is not.
pub fn offset_delay_ns(t1: i64, t2: i64, t3: i64, t4: i64) -> (i64, i64) {
    let a = t2.saturating_sub(t1);
    let b = t3.saturating_sub(t4);
    let offset = (a >> 1).saturating_add(b >> 1).saturating_add(a & b & 1);
    let delay = t4
        .saturating_sub(t1)
        .saturating_sub(t3.saturating_sub(t2))
        .max(0);
    (offset, delay)
}

/// Kiss-o'-Death backoff in seconds: `DENY` / `RSTR` 24 h, anything else 1 h.
pub fn kod_backoff_s(code: [u8; 4]) -> i64 {
    match &code {
        b"DENY" | b"RSTR" => KOD_BACKOFF_DENY_S,
        _ => KOD_BACKOFF_RATE_S,
    }
}

/// Backoff after `RATE` and unknown kiss codes.
pub const KOD_BACKOFF_RATE_S: i64 = 3_600;
/// Backoff after `DENY` / `RSTR`.
pub const KOD_BACKOFF_DENY_S: i64 = 86_400;
