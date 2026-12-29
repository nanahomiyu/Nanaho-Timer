//! Server table, pool families and the time-zone / Sync Region mapping (spec 10.5).

/// Every NTP server the apps may contact. Index = host id across the FFI.
pub const HOSTS: [&str; 17] = [
    "time.cloudflare.com",
    "time.google.com",
    "time.apple.com",
    "time.nist.gov",
    "ntp.nict.jp",
    "ntp.aliyun.com",
    "ntp.tencent.com",
    "cn.pool.ntp.org",
    "stdtime.gov.hk",
    "time.smg.gov.mo",
    "time.stdtime.gov.tw",
    "tock.stdtime.gov.tw",
    "mst.sirim.my",
    "0.my.pool.ntp.org",
    "0.au.pool.ntp.org",
    "1.au.pool.ntp.org",
    "0.us.pool.ntp.org",
];
/// Number of hosts in [`HOSTS`].
pub const HOST_COUNT: usize = HOSTS.len();

pub(crate) const NIST: u8 = 3;
pub(crate) const NICT: u8 = 4;

/// Minimum spacing between two packets to one host, in ms (spec 10.6).
pub const fn host_min_interval_ms(host: u8) -> i64 {
    match host {
        NIST => 4_000,
        7 | 13 | 14 | 15 | 16 => 2_000, // *.pool.ntp.org
        _ => 0,
    }
}

/// Rolling one-hour packet budget of a host, or `None` (spec 10.6).
pub const fn host_hourly_budget(host: u8) -> Option<usize> {
    if host == NICT {
        Some(NICT_HOURLY_BUDGET)
    } else {
        None
    }
}

/// NICT's published per-client limit, packets per hour.
pub const NICT_HOURLY_BUDGET: usize = 20;

/// The host's DNS name (empty for an unknown id).
pub fn host_name(host: u8) -> &'static str {
    HOSTS.get(usize::from(host)).copied().unwrap_or("")
}

/// A server pool.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Family {
    Auto = 0,
    Cloudflare = 1,
    Cn = 2,
    Hk = 3,
    Mo = 4,
    Jp = 5,
    Tw = 6,
    My = 7,
    Au = 8,
    Us = 9,
}

/// Every family, in code order.
pub const FAMILIES: [Family; 10] = [
    Family::Auto,
    Family::Cloudflare,
    Family::Cn,
    Family::Hk,
    Family::Mo,
    Family::Jp,
    Family::Tw,
    Family::My,
    Family::Au,
    Family::Us,
];

impl Family {
    /// The family's stable name (1.2.x provider-family strings).
    pub const fn name(self) -> &'static str {
        match self {
            Family::Auto => "auto",
            Family::Cloudflare => "cloudflare-ntp",
            Family::Cn => "cn",
            Family::Hk => "hk",
            Family::Mo => "mo",
            Family::Jp => "jp",
            Family::Tw => "tw",
            Family::My => "my",
            Family::Au => "au",
            Family::Us => "us",
        }
    }

    /// Family from its code (unknown codes give `Auto`).
    pub fn from_code(code: u8) -> Family {
        FAMILIES
            .get(usize::from(code))
            .copied()
            .unwrap_or(Family::Auto)
    }

    /// Host ids in cold-start order.
    pub const fn hosts(self) -> &'static [u8] {
        match self {
            Family::Auto => &[0, 1, 2, 3, 4, 5],
            Family::Cloudflare => &[0],
            Family::Cn => &[5, 6, 2, 0, 7],
            Family::Hk => &[8, 0, 2, 1, 4],
            Family::Mo => &[9, 8, 0, 1, 2],
            Family::Jp => &[4, 0, 1, 2],
            Family::Tw => &[10, 11, 0, 1, 4],
            Family::My => &[12, 13, 0, 1, 2],
            Family::Au => &[14, 15, 0, 1, 2],
            Family::Us => &[3, 0, 1, 2, 16],
        }
    }
}

/// IANA zones of the United States (`America/*` is shared with Canada and Latin
/// America, so US zones are an explicit set, never a prefix).
const US_ZONES: [&str; 34] = [
    "America/New_York",
    "America/Detroit",
    "America/Kentucky/Louisville",
    "America/Kentucky/Monticello",
    "America/Indiana/Indianapolis",
    "America/Indiana/Vincennes",
    "America/Indiana/Winamac",
    "America/Indiana/Marengo",
    "America/Indiana/Petersburg",
    "America/Indiana/Vevay",
    "America/Chicago",
    "America/Indiana/Tell_City",
    "America/Indiana/Knox",
    "America/Menominee",
    "America/North_Dakota/Center",
    "America/North_Dakota/New_Salem",
    "America/North_Dakota/Beulah",
    "America/Denver",
    "America/Boise",
    "America/Phoenix",
    "America/Los_Angeles",
    "America/Anchorage",
    "America/Juneau",
    "America/Sitka",
    "America/Metlakatla",
    "America/Yakutat",
    "America/Nome",
    "America/Adak",
    "Pacific/Honolulu",
    "EST5EDT",
    "CST6CDT",
    "MST7MDT",
    "PST8PDT",
    "Navajo",
];

/// Cold-start family for an OS time zone (IANA id; surrounding ASCII whitespace
/// ignored). Anything without a regional anchor gives `Auto`.
pub fn select_pool_by_tz(tz: &str) -> Family {
    let tz = tz.trim_matches(|c: char| c.is_ascii_whitespace());
    match tz {
        "Asia/Shanghai" | "Asia/Urumqi" | "Asia/Chongqing" | "Asia/Harbin" | "PRC" => Family::Cn,
        "Asia/Hong_Kong" => Family::Hk,
        "Asia/Macau" => Family::Mo,
        "Asia/Tokyo" | "Japan" => Family::Jp,
        "Asia/Taipei" => Family::Tw,
        "Asia/Kuala_Lumpur" | "Asia/Kuching" => Family::My,
        _ if tz.starts_with("Australia/") || tz == "Antarctica/Macquarie" => Family::Au,
        _ if US_ZONES.contains(&tz) || tz.starts_with("US/") => Family::Us,
        _ => Family::Auto,
    }
}

/// The family a Sync Region forces, or `None` for `detect` (and for unknown
/// values, so a hand-edited setting can never strand a user on no pool).
pub fn forced_family(region: &str) -> Option<Family> {
    match region {
        "global" => Some(Family::Auto),
        "cn" => Some(Family::Cn),
        "hk" => Some(Family::Hk),
        "mo" => Some(Family::Mo),
        "jp" => Some(Family::Jp),
        "tw" => Some(Family::Tw),
        "my" => Some(Family::My),
        "au" => Some(Family::Au),
        "us" => Some(Family::Us),
        _ => None,
    }
}
