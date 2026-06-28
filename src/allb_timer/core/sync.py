from __future__ import annotations

import math
import socket
import struct
import sys
import threading
import time
from collections import defaultdict, deque
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass, field
from statistics import median
from typing import Iterable

NTP_EPOCH_OFFSET_SECONDS = 2_208_988_800
NS_PER_SECOND = 1_000_000_000
NS_PER_MS = 1_000_000
MAX_SAMPLES_PER_SERVER = 8

# A warm-start offset older than this is discarded — drift alone makes it
# untrustworthy. Matches the Kotlin / Swift constants.
OFFSET_CACHE_MAX_AGE_S = 7 * 24 * 3600

# Safety floor on crystal drift for the warm-start uncertainty inflation.
# Even a device with low *measured* drift might have sat unpowered for a
# day; this floor keeps the seed honest in that case.
OFFSET_CACHE_DRIFT_FLOOR_PPM = 50.0

# iburst cap. On cold start we send at most this many probes per host,
# spaced by ``IBURST_INTRA_PROBE_SPACING_MS``, then back off to the
# steady-state cadence. 4 packets per host stays inside NICT Japan's
# stated public-pool policy of <=20 requests per hour per client.
IBURST_PACKETS_PER_HOST = 4
IBURST_INTRA_PROBE_SPACING_MS = 2000

# The goal is "cross-region under 10 ms" between any two devices. To reach it
# we probe multiple *independent* stratum-1 anycast services in parallel and
# let the median of the medians converge to true UTC. Each family below is an
# operator-diverse set so one broken vendor cannot skew the answer.
#
# - Cloudflare is anycast and usually the lowest-RTT endpoint worldwide.
# - Google's time.google.com is anycast stratum-1 with leap smearing.
# - NIST and Apple exist so the West-Pacific / North-America split has a
#   second source of truth that the client can compare against.
# - Aliyun and NICT are regional stratum-1 anchors for users in Japan, China,
#   Korea, Singapore, Australia. Without them a device in Tokyo ends up with
#   30-80 ms RTT samples to Cloudflare US pops.
PROVIDER_FAMILIES: dict[str, tuple[str, ...]] = {
    "auto": (
        "time.cloudflare.com",
        "time.google.com",
        "time.apple.com",
        "time.nist.gov",
        "time1.google.com",
        "time2.google.com",
        "ntp.nict.jp",
        "ntp.aliyun.com",
    ),
    "cloudflare-ntp": ("time.cloudflare.com",),
    "google-ntp": (
        "time.google.com",
        "time1.google.com",
        "time2.google.com",
        "time3.google.com",
        "time4.google.com",
    ),
    "apple-ntp": ("time.apple.com", "time1.apple.com", "time2.apple.com"),
    "asia-ntp": ("ntp.nict.jp", "ntp.aliyun.com", "time.cloudflare.com"),
    "nist-ntp": ("time.nist.gov", "time-a-g.nist.gov", "time-b-g.nist.gov"),
}

# Regional subsets used on cold start to cut RTT and avoid GFW-unreliable
# hosts for mainland-CN users. Each subset keeps >=3 operators so the
# falseticker rejection still has diversity; we fall back to ``auto`` when
# the regional subset fails to produce 3 agreeing servers. Cross-platform
# contract — mirrored in Kotlin ``NtpSyncClient.kt`` and Swift
# ``NTPClient.swift``.
REGIONAL_POOLS: dict[str, tuple[str, ...]] = {
    # Mainland China: drop Google + NIST. The CN-international gateway
    # throttles UDP/123 to these trans-Pacific hosts, inflating RTT past
    # the 200 ms hard cap (USENIX Security '24 GFWeb study found no
    # NTP-level GFW blocking — the failure mode is gateway UDP rate-
    # limiting, not DNS/IP blackholing). Apple resolves to an internal
    # CN-adjacent mirror via CNAME so it stays useful here.
    "cn": (
        "ntp.aliyun.com",
        "ntp.tencent.com",
        "cn.pool.ntp.org",
        "time.apple.com",
        "time.cloudflare.com",
    ),
    "hk": (
        "stdtime.gov.hk",
        "time.cloudflare.com",
        "time.apple.com",
        "time.google.com",
        "ntp.nict.jp",
    ),
    "jp": (
        "ntp.nict.jp",
        "time.cloudflare.com",
        "time.google.com",
        "time.apple.com",
    ),
    "tw": (
        "time.stdtime.gov.tw",
        "tock.stdtime.gov.tw",
        "time.cloudflare.com",
        "time.google.com",
        "ntp.nict.jp",
    ),
    "au": (
        "0.au.pool.ntp.org",
        "1.au.pool.ntp.org",
        "time.cloudflare.com",
        "time.google.com",
        "time.apple.com",
    ),
    # Macau: anchor on the SMG (Meteorological and Geophysical Bureau)
    # national time service, then borrow Hong Kong's stratum-1
    # ``stdtime.gov.hk`` (~60 km away, same network neighbourhood) before
    # falling out to global anycast. mo.pool.ntp.org is effectively empty
    # (0 active IPv4 servers) so it is deliberately NOT used.
    "mo": (
        "time.smg.gov.mo",
        "stdtime.gov.hk",
        "time.cloudflare.com",
        "time.google.com",
        "time.apple.com",
    ),
    # Malaysia: anchor on SIRIM's ``mst.sirim.my`` (the national metrology
    # institute's stratum-1 Malaysian Standard Time source) plus the local
    # NTP pool, then global anycast. Cloudflare/Google/Apple all have
    # Singapore PoPs so trans-regional RTT stays low.
    "my": (
        "mst.sirim.my",
        "0.my.pool.ntp.org",
        "time.cloudflare.com",
        "time.google.com",
        "time.apple.com",
    ),
    # United States: NIST's ``time.nist.gov`` anycast is the national
    # reference, joined by the global operators (all US-headquartered with
    # dense domestic PoPs) and the large, healthy US NTP pool.
    "us": (
        "time.nist.gov",
        "time.cloudflare.com",
        "time.google.com",
        "time.apple.com",
        "0.us.pool.ntp.org",
    ),
}


# IANA zones that map to the United States ``us`` regional pool. The
# ``America/*`` prefix is shared with Canada, Mexico, the Caribbean, and
# South America, so we cannot match on prefix — these are the explicit US
# zones from the tz database (50 states + DC). Cross-platform contract —
# mirrored in Kotlin ``NtpSyncClient.kt`` and Swift ``NTPClient.swift``.
_US_IANA_ZONES: frozenset[str] = frozenset(
    {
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
        # POSIX-style and legacy aliases Windows / older systems may report.
        "EST5EDT",
        "CST6CDT",
        "MST7MDT",
        "PST8PDT",
        "Navajo",
    }
)


# Windows ships timezones via the registry under display names that vary by
# system language. ``datetime.now().astimezone()`` on Windows returns a plain
# ``datetime.timezone`` whose ``str()`` is the *localized* name (for example
# ``"中國標準時間"`` on a Chinese-language system), and `select_pool_by_tz`
# only knows IANA identifiers. Without translation, every Windows user falls
# through to the universal `auto` pool and the regional optimisation never
# fires. We map the small set of Windows registry zones that overlap with
# our regional pools to a representative IANA name.
#
# Note: Microsoft's "China Standard Time" *includes Hong Kong, Macau, and
# Urumqi* — there is no separate "Hong Kong Standard Time" on Windows.
# Hong Kong users have to be disambiguated from mainland China users by
# locale (zh-HK), see ``_resolve_windows_china_zone_iana``.
WINDOWS_TZ_TO_IANA: dict[str, str] = {
    # Japan.
    "Tokyo Standard Time": "Asia/Tokyo",
    # Taiwan.
    "Taipei Standard Time": "Asia/Taipei",
    # Australia (covers the regional zones — all map to `au`).
    "AUS Eastern Standard Time": "Australia/Sydney",
    "AUS Central Standard Time": "Australia/Adelaide",
    "Cen. Australia Standard Time": "Australia/Adelaide",
    "E. Australia Standard Time": "Australia/Brisbane",
    "Tasmania Standard Time": "Australia/Hobart",
    "W. Australia Standard Time": "Australia/Perth",
}


def _windows_user_geo_name() -> str:
    """Return the Windows "Country or region" ISO code, e.g. ``"HK"``.

    Reads the per-user *home location* via ``GetUserDefaultGeoName``
    (Windows 10 1709+), which returns an ISO 3166-1 two-letter region
    code (``HK`` / ``CN`` / ``TW`` / ``MO`` / ``JP`` …) — the user's
    **location**, set under Settings → Time & language → Region.

    This is the correct signal for disambiguating Hong Kong from
    mainland China when the registry reports the shared "China Standard
    Time" zone. The previous implementation keyed off the *display
    language* (``GetUserDefaultLocaleName``), which misclassifies the
    large population of HK users who run English Windows or pick
    Traditional Chinese as ``zh-TW``/``zh-Hant`` — none of which end in
    ``-hk`` — as mainland, silently dropping ``stdtime.gov.hk`` + Google
    + NIST and routing them to the GFW-oriented CN pool.

    Empty string (uppercased) on any failure or non-Windows, including
    pre-1709 systems where ``GetUserDefaultGeoName`` is absent — callers
    fall back to the locale signal in that case.
    """
    if sys.platform != "win32":
        return ""
    try:
        import ctypes

        # GEO_NAME codes are short ISO strings; 16 wchars is ample.
        buf = ctypes.create_unicode_buffer(16)
        if ctypes.windll.kernel32.GetUserDefaultGeoName(buf, 16) == 0:
            return ""
        return (buf.value or "").strip().upper()
    except (OSError, AttributeError, ImportError):
        # AttributeError covers pre-1709 Windows where the export is
        # missing — fall back to the locale-based disambiguation.
        return ""


def _windows_user_locale_name() -> str:
    """Return the Windows per-user locale (BCP-47), e.g. ``"zh-HK"``.

    Empty string on any failure or non-Windows. Secondary fallback for
    Hong Kong / mainland disambiguation when ``GetUserDefaultGeoName``
    is unavailable (pre-1709 Windows) — locale ``zh-HK`` is then the
    best remaining Windows-side hint that a user is in Hong Kong.
    """
    if sys.platform != "win32":
        return ""
    try:
        import ctypes

        buf = ctypes.create_unicode_buffer(85)
        if ctypes.windll.kernel32.GetUserDefaultLocaleName(buf, 85) == 0:
            return ""
        return buf.value or ""
    except (OSError, AttributeError, ImportError):
        return ""


def _resolve_windows_china_zone_iana() -> str:
    """Decide between mainland CN and Hong Kong for Windows "CST".

    Windows lumps Beijing / Chongqing / Hong Kong / Urumqi into a single
    ``China Standard Time`` registry zone, so ``tzutil /g`` cannot
    distinguish them. The CN regional NTP pool deliberately drops Google
    + NIST because they are GFW-unreliable on the mainland, but those
    same servers are perfectly reachable from HK and are the lowest-RTT
    option there. Misclassifying a HK user as mainland costs them the
    local stdtime.gov.hk anchor and the global stratum-1 diversity.

    No single Windows signal is reliable on its own, so we combine two:
    the per-user **home region** (``GetUserDefaultGeoName``) and the
    **display-language** locale (``GetUserDefaultLocaleName``). Each can
    be wrong or unset independently — e.g. a real HK user commonly sets
    their *region* to Taiwan (shared Traditional Chinese, app-store
    availability) while keeping a ``zh-HK`` display language; another
    runs English Windows (``en-US``) with their region correctly on Hong
    Kong. Keying off either signal alone misclassifies one of these; the
    union catches both.

    Decision order:

    1. ``geo == CN`` → mainland. A user *physically* on the mainland
       needs the GFW-aware pool (Google / NIST dropped) regardless of
       what language they read, so the region signal wins here outright.
    2. ``geo == HK`` → Hong Kong; ``geo == MO`` → Macau (its own pool,
       anchored on ``time.smg.gov.mo`` with ``stdtime.gov.hk`` nearby).
    3. Region is inconsistent with the "China Standard Time" zone
       (``TW`` — Taiwan has its own zone — ``US``, unset, or pre-1709
       empty): the region is noise, so fall back to the display
       language. ``zh-HK`` / ``zh-MO`` → Hong Kong.
    4. No clear signal → mainland default (the larger population; the
       manual Region override covers anyone this still gets wrong).
    """
    geo = _windows_user_geo_name()
    # (1) Physically-on-mainland signal wins — GFW reachability trumps
    #     whatever display language the user reads.
    if geo == "CN":
        return "Asia/Shanghai"
    # (2) Region explicitly Hong Kong / Macau (Macau has its own pool).
    if geo == "HK":
        return "Asia/Hong_Kong"
    if geo == "MO":
        return "Asia/Macau"
    # (3) Region is absent or inconsistent with this zone (e.g. "TW" while
    #     the OS reports China Standard Time) — defer to the language.
    locale_name = _windows_user_locale_name().lower()
    if locale_name.endswith("-mo") or "_mo" in locale_name:
        return "Asia/Macau"
    if locale_name.endswith("-hk") or "_hk" in locale_name:
        return "Asia/Hong_Kong"
    if locale_name.endswith("-cn") or "_cn" in locale_name:
        return "Asia/Shanghai"
    # (4) Genuinely undetectable — mainland default; manual override exists.
    return "Asia/Shanghai"


def read_windows_timezone_key_name() -> str | None:
    """Return the Windows registry timezone key name, or ``None``.

    Reads ``HKLM\\SYSTEM\\CurrentControlSet\\Control\\TimeZoneInformation
    \\TimeZoneKeyName`` (REG_SZ, present since Windows Vista) — the same
    English registry name that ``tzutil /g`` returns (e.g. ``"China
    Standard Time"``), regardless of the system display language.

    The launcher polls this once per second on the Tk main thread.
    Reading the registry takes microseconds; spawning ``tzutil`` via
    subprocess takes 50–200 ms on a typical Windows machine and caused
    a visible per-second micro-freeze in the packaged EXE.
    """
    if sys.platform != "win32":
        return None
    try:
        import winreg  # type: ignore[import-not-found]
    except ImportError:
        return None
    try:
        with winreg.OpenKey(
            winreg.HKEY_LOCAL_MACHINE,
            r"SYSTEM\CurrentControlSet\Control\TimeZoneInformation",
            0,
            winreg.KEY_READ,
        ) as key:
            value, _ = winreg.QueryValueEx(key, "TimeZoneKeyName")
    except OSError:
        return None
    if not isinstance(value, str):
        return None
    name = value.strip()
    return name or None


def _resolve_windows_iana_tz() -> str | None:
    """Ask Windows for the registry timezone name and translate to IANA.

    Returns ``None`` on any failure (non-Windows, registry read failed,
    unknown zone). The Windows registry timezone key name is always the
    English name (e.g. ``"China Standard Time"``) regardless of the
    system display language, so this works for zh-Hans / zh-Hant / ja
    installs that ``datetime.timezone.__str__`` would otherwise present
    in the local script.
    """
    if sys.platform != "win32":
        return None
    name = read_windows_timezone_key_name()
    if not name:
        return None
    if name == "China Standard Time":
        return _resolve_windows_china_zone_iana()
    return WINDOWS_TZ_TO_IANA.get(name)


def resolve_local_iana_tz(local_tz: object | None) -> str:
    """Best-effort conversion of a tzinfo into an IANA name string.

    `select_pool_by_tz` only matches IANA identifiers. Linux/macOS
    typically deliver a ``zoneinfo.ZoneInfo`` whose ``key`` attribute is
    the IANA name. Windows delivers a ``datetime.timezone`` whose
    ``str()`` is the localized display name — useless for matching. On
    Windows we therefore consult ``tzutil /g`` and translate via
    :data:`WINDOWS_TZ_TO_IANA`. Falls through to ``str(local_tz)`` so
    the function is never silently lossy when both paths fail.
    """
    if local_tz is None:
        return ""
    iana = getattr(local_tz, "key", None)
    if isinstance(iana, str) and iana:
        return iana
    windows_iana = _resolve_windows_iana_tz()
    if windows_iana:
        return windows_iana
    return str(local_tz)


def select_pool_by_tz(tz_name: str | None) -> str:
    """Pick a regional pool family name for an OS timezone.

    Returns one of the ``REGIONAL_POOLS`` keys when a regional anchor
    exists for the user's timezone, else ``"auto"``. Callers resolve the
    returned name to hosts via :func:`get_pool_hosts`.
    """
    if not tz_name:
        return "auto"
    tz = tz_name.strip()
    if tz in ("Asia/Shanghai", "Asia/Urumqi", "Asia/Chongqing", "Asia/Harbin", "PRC"):
        return "cn"
    if tz == "Asia/Hong_Kong":
        return "hk"
    if tz == "Asia/Macau":
        return "mo"
    if tz in ("Asia/Tokyo", "Japan"):
        return "jp"
    if tz == "Asia/Taipei":
        return "tw"
    if tz in ("Asia/Kuala_Lumpur", "Asia/Kuching"):
        return "my"
    if tz.startswith("Australia/") or tz == "Antarctica/Macquarie":
        return "au"
    if tz in _US_IANA_ZONES or tz.startswith("US/"):
        return "us"
    return "auto"


# Manual "Sync region" override values exposed in the UI. ``"detect"`` is
# the default (follow OS timezone detection); ``"global"`` forces the
# universal 8-server ``auto`` union; the remaining keys force a specific
# regional pool. Windows-only feature — mobile OSes classify correctly
# from a clean IANA name, so they expose no override.
SYNC_REGION_DETECT = "detect"
SYNC_REGION_GLOBAL = "global"
SYNC_REGION_VALUES: tuple[str, ...] = (
    SYNC_REGION_DETECT, "cn", "hk", "mo", "jp", "tw", "my", "au", "us", SYNC_REGION_GLOBAL,
)


def resolve_provider_family(sync_region: str, local_iana_tz: str | None) -> str:
    """Resolve a persisted ``sync_region`` override to a pool family name.

    ``"detect"`` defers to :func:`select_pool_by_tz` (the auto path);
    ``"global"`` maps to the universal ``"auto"`` union; any other valid
    region key is itself a pool family. An unrecognised value is treated
    as ``"detect"`` so a hand-edited config can never strand the user on
    a non-existent pool.
    """
    if sync_region == SYNC_REGION_GLOBAL:
        return "auto"
    if sync_region in SYNC_REGION_VALUES and sync_region != SYNC_REGION_DETECT:
        return sync_region
    return select_pool_by_tz(local_iana_tz)


def get_pool_hosts(family: str) -> tuple[str, ...]:
    """Resolve a pool family name to its hosts.

    Accepts keys from both ``PROVIDER_FAMILIES`` and ``REGIONAL_POOLS``.
    Unknown keys fall back to the universal 8-server ``auto`` pool.
    """
    if family in REGIONAL_POOLS:
        return REGIONAL_POOLS[family]
    if family in PROVIDER_FAMILIES:
        return PROVIDER_FAMILIES[family]
    return PROVIDER_FAMILIES["auto"]


# Samples above this round-trip time are dropped entirely — users on
# satellite or cellular links still sync via faster hosts rather than
# report UNSYNCED.
HARD_MAX_DELAY_MS = 200.0

# Servers excluded from steady-state widened / UNSYNCED-retry paths to
# respect per-provider rate limits. NICT Japan's public-pool policy is
# ≤ 20 req/hr/client (FAQ Q2-5); cold-start iburst sends 4 packets once
# (under the cap), but the steady-state widened path polls every ~15 s
# which would exceed the limit by 12×. Cold-start and manual re-sync
# do NOT skip these servers — they need the full pool for best accuracy.
# Cross-platform contract: mirrored in Kotlin ``NtpSyncClient.kt`` and
# Swift ``NTPClient.swift``.
STEADY_STATE_SKIP_HOSTS: frozenset[str] = frozenset({"ntp.nict.jp"})

# Kiss-o'-Death (RFC 8633 §5.4) backoff durations. When a server sends
# a KoD packet (stratum=0 + 4-byte kiss code), the client MUST back off.
# RATE → 1 hour (server is rate-limiting; retry later).
# DENY/RSTR → 24 hours (access denied/restricted; don't retry soon).
# Cross-platform contract — mirrored in Kotlin ``NtpSyncClient.kt`` and
# Swift ``NTPClient.swift``.
KOD_BACKOFF_RATE_S = 3600.0
KOD_BACKOFF_DENY_S = 86400.0


@dataclass(slots=True)
class NtpSample:
    server: str
    t1_wall_ns: int
    t2_utc_ns: int
    t3_utc_ns: int
    t4_wall_ns: int
    t4_mono_ns: int
    delay_ms: float
    offset_ms: float
    valid: bool = True
    error: str | None = None

    @property
    def utc_at_receive_ns(self) -> int:
        return self.t4_wall_ns + int(self.offset_ms * NS_PER_MS)


@dataclass(slots=True)
class SyncEstimate:
    provider_family: str
    state: str
    network_bound_ms: float
    drift_bound_ms: float
    presentation_bound_ms: float
    scheduler_bound_ms: float
    uncertainty_ms: float
    last_good_sync_age_ms: float
    accepted_servers: tuple[str, ...]
    last_offset_ms: float


@dataclass(slots=True)
class _ServerEstimate:
    server: str
    offset_ms: float
    bound_ms: float
    best_sample: NtpSample


@dataclass(slots=True)
class OffsetCache:
    """Warm-start offset for :class:`DisciplinedClock`.

    Persisted across launches so a cold start can come up in HOLDOVER
    instead of SEARCHING. The first NTP packet after launch then
    collapses uncertainty to GREEN in one round-trip rather than the
    3-8 s it previously took to fill the burst pipeline.

    Cross-platform contract: the JSON shape is identical to the Android
    ``ConfigStore`` keys and the Apple ``UserDefaults`` keys — mirror
    any schema change on all three platforms.
    """

    offset_ms: float
    uncertainty_ms: float
    drift_ppm: float
    wallclock_at_save_utc_ms: int
    # Host → last-resolved IP string. Populated by successful probes so
    # warm starts can skip the DNS round-trip. The schema is in place
    # for Phase 1; wiring it into ``NtpClient.probe`` lands in Phase 2.
    host_ips: dict[str, str] = field(default_factory=dict)

    def age_seconds(self, now_wall_ms: int | None = None) -> float:
        now = int(time.time() * 1000) if now_wall_ms is None else now_wall_ms
        return max((now - self.wallclock_at_save_utc_ms) / 1000.0, 0.0)

    def is_fresh(self, now_wall_ms: int | None = None) -> bool:
        return self.age_seconds(now_wall_ms) < OFFSET_CACHE_MAX_AGE_S

    def seed_uncertainty_ms(self, now_wall_ms: int | None = None) -> float:
        """Inflate saved uncertainty by measured drift + a safety floor.

        Uses RSS of the saved uncertainty and the drift-over-elapsed-time,
        then adds a ``OFFSET_CACHE_DRIFT_FLOOR_PPM`` safety floor so a
        device with artificially-low measured drift still reports an
        honest bound if it sat unpowered for a day.
        """
        age_s = self.age_seconds(now_wall_ms)
        drift_bound_ms = abs(self.drift_ppm) * age_s * 1000.0 / 1_000_000.0
        rss = math.sqrt(self.uncertainty_ms * self.uncertainty_ms + drift_bound_ms * drift_bound_ms)
        floor_ms = OFFSET_CACHE_DRIFT_FLOOR_PPM * age_s * 1000.0 / 1_000_000.0
        return rss + floor_ms

    def to_dict(self) -> dict[str, object]:
        return {
            "offset_ms": round(self.offset_ms, 3),
            "uncertainty_ms": round(self.uncertainty_ms, 3),
            "drift_ppm": round(self.drift_ppm, 3),
            "wallclock_at_save_utc_ms": int(self.wallclock_at_save_utc_ms),
            "host_ips": dict(self.host_ips),
        }

    @classmethod
    def from_dict(cls, data: object) -> "OffsetCache | None":
        if not isinstance(data, dict):
            return None
        try:
            raw_ips = data.get("host_ips") or {}
            host_ips: dict[str, str] = {}
            if isinstance(raw_ips, dict):
                for key, value in raw_ips.items():
                    if isinstance(key, str) and isinstance(value, str):
                        host_ips[key] = value
            return cls(
                offset_ms=float(data.get("offset_ms", 0.0)),
                uncertainty_ms=float(data.get("uncertainty_ms", 999.0)),
                drift_ppm=float(data.get("drift_ppm", 0.0)),
                wallclock_at_save_utc_ms=int(data.get("wallclock_at_save_utc_ms", 0)),
                host_ips=host_ips,
            )
        except (TypeError, ValueError):
            return None


def _clamp(value: float, low: float, high: float) -> float:
    return max(low, min(value, high))


def compute_offset_delay_ns(t1_ns: int, t2_ns: int, t3_ns: int, t4_ns: int) -> tuple[int, int]:
    offset_ns = ((t2_ns - t1_ns) + (t3_ns - t4_ns)) // 2
    delay_ns = (t4_ns - t1_ns) - (t3_ns - t2_ns)
    return offset_ns, max(delay_ns, 0)


def _mad(values: Iterable[float]) -> float:
    values = list(values)
    if not values:
        return 0.0
    center = median(values)
    deviations = [abs(value - center) for value in values]
    return float(median(deviations))


def _linear_regression_drift_ppm(points: list[tuple[int, int]]) -> float:
    if len(points) < 2:
        return 0.0
    x0 = points[0][0]
    y0 = points[0][1]
    xs = [point[0] - x0 for point in points]
    ys = [point[1] - y0 for point in points]
    n = len(points)
    x_mean = sum(xs) / n
    y_mean = sum(ys) / n
    numerator = sum((x - x_mean) * (y - y_mean) for x, y in zip(xs, ys))
    denominator = sum((x - x_mean) ** 2 for x in xs)
    if denominator == 0:
        return 0.0
    slope = numerator / denominator
    return (slope - 1.0) * 1_000_000.0


def _unix_ns_to_ntp_timestamp(unix_ns: int) -> tuple[int, int]:
    seconds = (unix_ns // NS_PER_SECOND) + NTP_EPOCH_OFFSET_SECONDS
    nanos = unix_ns % NS_PER_SECOND
    fraction = (nanos << 32) // NS_PER_SECOND
    return seconds, fraction


def _ntp_timestamp_to_unix_ns(seconds: int, fraction: int) -> int:
    unix_seconds = seconds - NTP_EPOCH_OFFSET_SECONDS
    nanos = (fraction * NS_PER_SECOND) >> 32
    return (unix_seconds * NS_PER_SECOND) + nanos


class NtpClient:
    def __init__(self) -> None:
        # Per-server KoD backoff expiry (monotonic seconds). A server in
        # this dict is skipped by ``probe()`` until the expiry passes.
        # Cross-platform contract — mirrored in Kotlin ``NtpSyncClient.kt``
        # and Swift ``NTPClient.swift``.
        self._backoff_until: dict[str, float] = {}

    def probe(self, server: str, timeout_ms: int = 1200) -> NtpSample:
        # Check KoD backoff first — a server that sent RATE/DENY must not
        # be re-probed until its backoff window expires (RFC 8633 §5.4).
        now_mono = time.monotonic()
        backoff = self._backoff_until.get(server)
        if backoff is not None and now_mono < backoff:
            return NtpSample(
                server=server,
                t1_wall_ns=time.time_ns(),
                t2_utc_ns=0,
                t3_utc_ns=0,
                t4_wall_ns=time.time_ns(),
                t4_mono_ns=time.monotonic_ns(),
                delay_ms=float("inf"),
                offset_ms=0.0,
                valid=False,
                error=f"backed off until {backoff:.0f} (KoD)",
            )
        # Each address attempt gets a fresh transmit timestamp. Capturing
        # ``t1`` once before the loop would inflate ``delay`` on the second
        # address by the first attempt's timeout, which on a dual-stack
        # host with a dead IPv6 entry would push the IPv4 sample past the
        # 200 ms hard cap and silently mark the host dead.
        last_error: str | None = None
        last_t1_wall_ns = time.time_ns()
        last_t1_mono_ns = time.monotonic_ns()
        try:
            address_infos = socket.getaddrinfo(server, 123, type=socket.SOCK_DGRAM)
        except OSError as exc:
            last_error = str(exc)
            address_infos = []
        for family, socktype, proto, _, sockaddr in address_infos:
            if family not in (socket.AF_INET, socket.AF_INET6):
                continue
            packet = bytearray(48)
            packet[0] = 0x23
            t1_wall_ns = time.time_ns()
            t1_mono_ns = time.monotonic_ns()
            last_t1_wall_ns = t1_wall_ns
            last_t1_mono_ns = t1_mono_ns
            tx_seconds, tx_fraction = _unix_ns_to_ntp_timestamp(t1_wall_ns)
            struct.pack_into("!II", packet, 40, tx_seconds, tx_fraction)
            sock = socket.socket(family, socktype, proto)
            try:
                sock.settimeout(timeout_ms / 1000.0)
                sock.sendto(packet, sockaddr)
                data, _ = sock.recvfrom(512)
                t4_wall_ns = time.time_ns()
                t4_mono_ns = time.monotonic_ns()
                if len(data) < 48:
                    raise OSError("short NTP reply")
                originate = struct.unpack_from("!II", data, 24)
                if originate != (tx_seconds, tx_fraction):
                    raise OSError("originate timestamp mismatch")
                # KoD detection (RFC 8633 §5.4): stratum == 0 means the
                # server is sending a Kiss-o'-Death packet. The 4-byte
                # kiss code at offset 12 tells the client what to do.
                stratum = data[1]
                if stratum == 0:
                    kiss_code = data[12:16]
                    self._apply_kod_backoff(server, kiss_code, time.monotonic())
                    raise OSError(f"KoD: {kiss_code.decode('ascii', errors='replace')}")
                recv_seconds, recv_fraction = struct.unpack_from("!II", data, 32)
                xmt_seconds, xmt_fraction = struct.unpack_from("!II", data, 40)
                t2_utc_ns = _ntp_timestamp_to_unix_ns(recv_seconds, recv_fraction)
                t3_utc_ns = _ntp_timestamp_to_unix_ns(xmt_seconds, xmt_fraction)
                offset_ns, delay_ns = compute_offset_delay_ns(t1_wall_ns, t2_utc_ns, t3_utc_ns, t4_wall_ns)
                return NtpSample(
                    server=server,
                    t1_wall_ns=t1_wall_ns,
                    t2_utc_ns=t2_utc_ns,
                    t3_utc_ns=t3_utc_ns,
                    t4_wall_ns=t4_wall_ns,
                    t4_mono_ns=max(t1_mono_ns, t4_mono_ns),
                    delay_ms=delay_ns / NS_PER_MS,
                    offset_ms=offset_ns / NS_PER_MS,
                )
            except OSError as exc:
                last_error = str(exc)
            finally:
                sock.close()
        return NtpSample(
            server=server,
            t1_wall_ns=last_t1_wall_ns,
            t2_utc_ns=last_t1_wall_ns,
            t3_utc_ns=last_t1_wall_ns,
            t4_wall_ns=last_t1_wall_ns,
            t4_mono_ns=last_t1_mono_ns,
            delay_ms=float("inf"),
            offset_ms=0.0,
            valid=False,
            error=last_error or "name resolution failed",
        )

    def _apply_kod_backoff(self, server: str, kiss_code: bytes, now_mono: float) -> None:
        """Set the per-server backoff expiry based on the kiss code.

        ``RATE`` → 1 hour (server is rate-limiting; retry later).
        ``DENY`` / ``RSTR`` → 24 hours (access denied/restricted).
        Any other kiss code → 1 hour (conservative default).
        """
        if kiss_code == b"RATE":
            self._backoff_until[server] = now_mono + KOD_BACKOFF_RATE_S
        elif kiss_code in (b"DENY", b"RSTR"):
            self._backoff_until[server] = now_mono + KOD_BACKOFF_DENY_S
        else:
            # Unknown KoD codes get the conservative RATE backoff.
            self._backoff_until[server] = now_mono + KOD_BACKOFF_RATE_S


class DisciplinedClock:
    def __init__(
        self,
        provider_family: str = "cloudflare-ntp",
        frame_rate_hz: float = 60.0,
        scheduler_bound_ms: float = 1.5,
    ) -> None:
        if provider_family not in PROVIDER_FAMILIES and provider_family not in REGIONAL_POOLS:
            raise ValueError(f"unknown provider family: {provider_family}")
        self.provider_family = provider_family
        self.frame_rate_hz = frame_rate_hz
        self.presentation_bound_ms = max(1000.0 / frame_rate_hz / 2.0, 4.0)
        # Cross-platform contract: Apple / Android pass scheduler_bound_ms
        # values below 1.0 (they use 0.6 at 120 Hz). Clamping to >= 1.0
        # here would silently make Windows label the same network
        # differently from mobile — keep the lower bound loose.
        self.scheduler_bound_ms = _clamp(scheduler_bound_ms, 0.1, 6.0)
        self.network_bound_ms = 999.0
        self.last_offset_ms = 0.0
        self.drift_ppm = 0.0
        self.utc_ref_ns: int | None = None
        self.mono_ref_ns: int | None = None
        self.last_good_sync_mono_ns: int | None = None
        self._slew_start_mono_ns: int | None = None
        self._slew_end_mono_ns: int | None = None
        self._slew_total_ns = 0
        self._sample_history: dict[str, deque[NtpSample]] = defaultdict(lambda: deque(maxlen=MAX_SAMPLES_PER_SERVER))
        self._points: deque[tuple[int, int]] = deque(maxlen=32)
        self._lock = threading.RLock()
        self.bootstrap_from_system_time()

    def bootstrap_from_system_time(self) -> None:
        with self._lock:
            self.utc_ref_ns = time.time_ns()
            self.mono_ref_ns = time.monotonic_ns()
            self.last_good_sync_mono_ns = None
            self.network_bound_ms = 35.0
            self.last_offset_ms = 0.0
            self.drift_ppm = 0.0
            self._slew_start_mono_ns = None
            self._slew_end_mono_ns = None
            self._slew_total_ns = 0

    def seed_from_cache(self, cache: OffsetCache, now_wall_ms: int | None = None) -> bool:
        """Warm-start the disciplined clock from a persisted offset.

        Folds the cached offset in as a slew and reports the state machine
        as HOLDOVER (rather than UNSYNCED). The first live NTP observation
        then supersedes the seed. Returns ``True`` when the seed was
        applied, ``False`` when the cache was stale and ignored.
        """
        if not cache.is_fresh(now_wall_ms):
            return False
        with self._lock:
            if self.utc_ref_ns is None or self.mono_ref_ns is None:
                self.bootstrap_from_system_time()
            assert self.utc_ref_ns is not None
            now_mono = time.monotonic_ns()
            self._materialize(now_mono)
            assert self.utc_ref_ns is not None
            residual_ns = int(cache.offset_ms * NS_PER_MS)
            if abs(cache.offset_ms) <= 50.0:
                self._slew_start_mono_ns = now_mono
                self._slew_end_mono_ns = now_mono + int(750.0 * NS_PER_MS)
                self._slew_total_ns = residual_ns
            else:
                self.utc_ref_ns += residual_ns
            self.last_offset_ms = cache.offset_ms
            self.drift_ppm = _clamp(cache.drift_ppm, -200.0, 200.0)
            self.network_bound_ms = cache.seed_uncertainty_ms(now_wall_ms)
            # Backdate "last good sync" by 61 s so the state machine
            # reports HOLDOVER — the cached offset is strictly less
            # trustworthy than a fresh NTP observation, and the UI
            # should reflect that until the first real burst lands.
            self.last_good_sync_mono_ns = now_mono - int(61_000 * NS_PER_MS)
            return True

    def snapshot_cache(self) -> OffsetCache | None:
        """Return the persistable offset snapshot, or ``None`` if never synced."""
        with self._lock:
            if self.last_good_sync_mono_ns is None:
                return None
            return OffsetCache(
                offset_ms=self.last_offset_ms,
                uncertainty_ms=self.network_bound_ms,
                drift_ppm=self.drift_ppm,
                wallclock_at_save_utc_ms=int(time.time() * 1000),
            )

    def authoritative_utc_ns(self, mono_now_ns: int | None = None) -> int:
        with self._lock:
            mono_now_ns = time.monotonic_ns() if mono_now_ns is None else mono_now_ns
            if self.utc_ref_ns is None or self.mono_ref_ns is None:
                self.bootstrap_from_system_time()
            assert self.utc_ref_ns is not None
            assert self.mono_ref_ns is not None
            elapsed_ns = mono_now_ns - self.mono_ref_ns
            disciplined_ns = self.utc_ref_ns + int(elapsed_ns * (1.0 + (self.drift_ppm / 1_000_000.0)))
            return disciplined_ns + self._current_slew_ns(mono_now_ns)

    def _current_slew_ns(self, mono_now_ns: int) -> int:
        if self._slew_start_mono_ns is None or self._slew_end_mono_ns is None:
            return 0
        if mono_now_ns <= self._slew_start_mono_ns:
            return 0
        if mono_now_ns >= self._slew_end_mono_ns:
            return self._slew_total_ns
        span = self._slew_end_mono_ns - self._slew_start_mono_ns
        progress = (mono_now_ns - self._slew_start_mono_ns) / span
        return int(self._slew_total_ns * progress)

    def _materialize(self, mono_now_ns: int) -> None:
        utc_now_ns = self.authoritative_utc_ns(mono_now_ns)
        self.utc_ref_ns = utc_now_ns
        self.mono_ref_ns = mono_now_ns
        self._slew_start_mono_ns = None
        self._slew_end_mono_ns = None
        self._slew_total_ns = 0

    def _apply_observation(self, target_utc_ns: int, target_mono_ns: int, network_bound_ms: float) -> None:
        self._materialize(target_mono_ns)
        assert self.utc_ref_ns is not None
        residual_ns = target_utc_ns - self.utc_ref_ns
        residual_ms = residual_ns / NS_PER_MS
        self.last_offset_ms = residual_ms
        self.network_bound_ms = network_bound_ms
        if abs(residual_ms) <= 4.0:
            duration_ms = 750.0
            self._slew_start_mono_ns = target_mono_ns
            self._slew_end_mono_ns = target_mono_ns + int(duration_ms * NS_PER_MS)
            self._slew_total_ns = residual_ns
        elif abs(residual_ms) <= 50.0:
            duration_ms = min(max(abs(residual_ms) / 4.0 * 1000.0, 1000.0), 10_000.0)
            self._slew_start_mono_ns = target_mono_ns
            self._slew_end_mono_ns = target_mono_ns + int(duration_ms * NS_PER_MS)
            self._slew_total_ns = residual_ns
        else:
            self.utc_ref_ns += residual_ns
        self.last_good_sync_mono_ns = target_mono_ns
        self._points.append((target_mono_ns, target_utc_ns))
        self.drift_ppm = _clamp(_linear_regression_drift_ppm(list(self._points)), -200.0, 200.0)

    def accept_samples(self, samples: Iterable[NtpSample]) -> SyncEstimate:
        valid_samples = [
            sample
            for sample in samples
            if sample.valid and math.isfinite(sample.delay_ms) and sample.delay_ms <= HARD_MAX_DELAY_MS
        ]
        with self._lock:
            for sample in valid_samples:
                self._sample_history[sample.server].append(sample)
            # Scope consensus to servers that responded *this round*. Otherwise
            # cold-start (regional pool) followed by steady-state
            # (cloudflare-only) keeps the cold-start hosts in consensus
            # forever — a cross-platform mismatch with Android/Apple, which
            # only consider the current round. ``valid_samples`` is empty
            # when every host failed; ``server_estimates`` therefore stays
            # empty and we fall through to the no-live-consensus branch.
            current_round_servers = {sample.server for sample in valid_samples}
            server_estimates: list[_ServerEstimate] = []
            for server in current_round_servers:
                history = self._sample_history[server]
                eligible = sorted(
                    (
                        sample
                        for sample in history
                        if sample.valid and sample.delay_ms <= HARD_MAX_DELAY_MS
                    ),
                    key=lambda item: item.delay_ms,
                )
                best = eligible[:3]
                if not best:
                    continue
                weights = [1.0 / max(sample.delay_ms, 1.0) ** 2 for sample in best]
                offset = sum(weight * sample.offset_ms for weight, sample in zip(weights, best)) / sum(weights)
                bound = max(best[0].delay_ms / 2.0, _mad([sample.offset_ms for sample in best]), 1.0)
                server_estimates.append(
                    _ServerEstimate(server=server, offset_ms=offset, bound_ms=bound, best_sample=best[0])
                )
            if not server_estimates:
                # Zero live consensus this round. Report it honestly via an
                # empty ``accepted_servers`` so cold-start callers can widen
                # to the universal pool. The previous bare ``self.estimate()``
                # defaulted to the *configured* host list, which made the
                # warm-start launcher think regional consensus existed even
                # when no host responded — and silently stay in HOLDOVER.
                return self.estimate(accepted_servers=())
            # First-pass median gives the consensus. Any server whose offset
            # disagrees with the consensus by more than 8 ms AND more than
            # 3x the MAD is almost certainly serving stale time (falseticker
            # in NTP lingo). The 8 ms floor is tighter than a 12 ms
            # floor so cross-region drift under 10 ms becomes achievable.
            median_offset = median([estimate.offset_ms for estimate in server_estimates])
            deviation = _mad([estimate.offset_ms for estimate in server_estimates])
            threshold = max(3.0 * deviation, 8.0)
            kept = [estimate for estimate in server_estimates if abs(estimate.offset_ms - median_offset) <= threshold]
            if not kept:
                kept = server_estimates
            # Heavily weight low-RTT servers. Squared-inverse RTT weighting
            # ensures a 5 ms local stratum-1 counts about 16x more than a
            # 20 ms remote one.
            weights = [1.0 / max(estimate.bound_ms, 1.0) ** 2 for estimate in kept]
            offset_round_ms = sum(weight * estimate.offset_ms for weight, estimate in zip(weights, kept)) / sum(weights)
            latest = max(kept, key=lambda estimate: estimate.best_sample.t4_mono_ns)
            target_mono_ns = latest.best_sample.t4_mono_ns
            target_utc_ns = latest.best_sample.t4_wall_ns + int(offset_round_ms * NS_PER_MS)
            # Network bound is the more pessimistic of (a) typical per-server
            # uncertainty and (b) actual disagreement between servers. Using
            # the max means a day where Cloudflare and Google disagree by
            # 15 ms is reported honestly instead of being averaged away.
            network_bound_ms = max(
                median([estimate.bound_ms for estimate in kept]),
                max(abs(estimate.offset_ms - offset_round_ms) for estimate in kept),
            )
            self._apply_observation(target_utc_ns, target_mono_ns, network_bound_ms)
            return self.estimate(accepted_servers=tuple(estimate.server for estimate in kept))

    def sync(
        self,
        rounds: int = 1,
        burst_size: int = 4,
        timeout_ms: int = 1200,
        intra_probe_spacing_ms: int = 250,
        provider_family: str | None = None,
        skip_hosts: frozenset[str] | None = None,
    ) -> SyncEstimate:
        """Probe every endpoint in parallel per burst, then feed the clock.

        Parallel probing means a first sync against 8 servers finishes in
        roughly ``timeout_ms`` instead of ``8 * timeout_ms``. That matters on
        cold start: users no longer stare at a disabled Start button while
        the app walks the NTP pool.

        ``provider_family`` lets callers run a one-shot round against a
        different pool without mutating shared ``self.provider_family``
        state. The launcher's manual re-sync worker and the background
        sync loop run on different threads; if both mutated
        ``self.provider_family`` right before calling ``sync()``;
        overlapping calls could have one round probe the *other* round's
        host family. Passing the family as an argument here keeps the
        per-call selection thread-local. If omitted, ``self.provider_family``
        is used (backward-compatible default).

        ``skip_hosts`` excludes specific servers from this round. The
        steady-state widened and UNSYNCED-retry paths pass
        :data:`STEADY_STATE_SKIP_HOSTS` to avoid hammering NICT Japan's
        ≤ 20 req/hr/client public-pool policy. Cold-start and manual
        re-sync leave this as ``None`` (probe the full pool). ``None``
        and an empty set are both no-ops.
        """
        client = NtpClient()
        samples: list[NtpSample] = []
        family = provider_family if provider_family is not None else self.provider_family
        endpoints = get_pool_hosts(family)
        if skip_hosts:
            endpoints = tuple(h for h in endpoints if h not in skip_hosts)
        # Cap the pool at 16 to avoid overwhelming low-end devices. Each
        # probe holds its own UDP socket so the pool size translates
        # directly to concurrent sockets.
        max_workers = min(max(len(endpoints), 1), 16)
        with ThreadPoolExecutor(max_workers=max_workers, thread_name_prefix="ntp") as pool:
            for round_index in range(rounds):
                for probe_index in range(burst_size):
                    futures = [
                        pool.submit(client.probe, endpoint, timeout_ms)
                        for endpoint in endpoints
                    ]
                    for future in as_completed(futures):
                        samples.append(future.result())
                    is_last = round_index == rounds - 1 and probe_index == burst_size - 1
                    if not is_last:
                        time.sleep(intra_probe_spacing_ms / 1000.0)
        result = self.accept_samples(samples)
        # ``estimate()`` reads ``self.provider_family`` for the
        # SyncEstimate's ``provider_family`` field, but a one-shot round
        # that overrode the family via the ``provider_family`` argument
        # was actually probing a different pool. Stamp the resolved
        # family onto the returned estimate so any caller that branches
        # on it sees the truth. Using a stack-local rebind here (not a
        # ``self._x`` field) keeps this thread-safe — concurrent rounds
        # cannot stomp each other.
        result.provider_family = family
        return result

    def estimate(self, accepted_servers: tuple[str, ...] | None = None) -> SyncEstimate:
        with self._lock:
            now_mono_ns = time.monotonic_ns()
            age_ms = 999_999.0
            if self.last_good_sync_mono_ns is not None:
                age_ms = (now_mono_ns - self.last_good_sync_mono_ns) / NS_PER_MS
            drift_bound_ms = abs(self.drift_ppm) * age_ms / 1_000_000.0
            uncertainty_ms = self.network_bound_ms + drift_bound_ms + self.presentation_bound_ms + self.scheduler_bound_ms
            # Thresholds chosen around the "visible centisecond" goal:
            #   GREEN <= 12 ms — visible delta between two devices should
            #                    land inside one centisecond tick.
            #   YELLOW <= 25 ms — off by one tick is possible; usable.
            #   RED   > 25 ms  — visibly out of sync at the centisecond level.
            if self.last_good_sync_mono_ns is None:
                state = "UNSYNCED"
            elif age_ms > 60_000.0:
                state = "HOLDOVER"
            elif uncertainty_ms <= 12.0:
                state = "GREEN"
            elif uncertainty_ms <= 25.0:
                state = "YELLOW"
            else:
                state = "RED"
            # ``accepted_servers is None`` ⇒ caller is asking for a passive
            # snapshot (no live round happened); fall back to the configured
            # pool so the UI has *some* host list to render. An *explicit*
            # empty tuple ⇒ caller ran a round and got zero live consensus,
            # which the launcher's widen gate must see verbatim. Using
            # ``accepted_servers or tuple(...)`` here would make an
            # explicit ``()`` indistinguishable from ``None`` and the
            # widen gate could never trip on warm-started zero-sample rounds.
            if accepted_servers is None:
                resolved_servers: tuple[str, ...] = tuple(get_pool_hosts(self.provider_family))
            else:
                resolved_servers = accepted_servers
            return SyncEstimate(
                provider_family=self.provider_family,
                state=state,
                network_bound_ms=round(self.network_bound_ms, 3),
                drift_bound_ms=round(drift_bound_ms, 3),
                presentation_bound_ms=round(self.presentation_bound_ms, 3),
                scheduler_bound_ms=round(self.scheduler_bound_ms, 3),
                uncertainty_ms=round(uncertainty_ms, 3),
                last_good_sync_age_ms=round(age_ms, 3),
                accepted_servers=resolved_servers,
                last_offset_ms=round(self.last_offset_ms, 3),
            )
