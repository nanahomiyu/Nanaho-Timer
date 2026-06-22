from __future__ import annotations

from dataclasses import dataclass
from datetime import UTC, date, datetime, time, timedelta, tzinfo
from zoneinfo import ZoneInfo

PREP_DURATION_MS = 180_000
BATTLE_DURATION_MS = 900_000
NS_PER_CENTISECOND = 10_000_000


@dataclass(slots=True)
class TimerSnapshot:
    phase: str
    remaining_ms: int
    battle_start_utc_ns: int
    prep_start_utc_ns: int
    battle_end_utc_ns: int


def normalize_battle_time(value: str) -> str:
    return _format_time_option(parse_battle_time(value))


def compose_battle_time(hour_12: str, minute: str, meridiem: str) -> str:
    hour = int(hour_12)
    minute_value = int(minute)
    suffix = meridiem.strip().upper()
    if hour < 1 or hour > 12:
        raise ValueError("hour must be between 1 and 12")
    if minute_value < 0 or minute_value > 59:
        raise ValueError("minute must be between 00 and 59")
    if suffix not in {"AM", "PM"}:
        raise ValueError("meridiem must be AM or PM")
    return f"{hour:02d}:{minute_value:02d} {suffix}"


def split_battle_time(value: str) -> tuple[str, str, str]:
    normalized = normalize_battle_time(value)
    time_part, meridiem = normalized.split(" ")
    hour, minute = time_part.split(":")
    return hour, minute, meridiem


def parse_battle_time(value: str) -> time:
    text = value.strip()
    if not text:
        raise ValueError("battle start time is required")
    for fmt in ("%I:%M %p", "%H:%M", "%H:%M:%S", "%I:%M:%S %p"):
        try:
            return datetime.strptime(text.upper(), fmt).time().replace(second=0, microsecond=0)
        except ValueError:
            continue
    raise ValueError("battle start time must look like 08:00 PM or 20:00")


def resolve_battle_start_utc_ns(
    battle_time_text: str,
    local_tz: tzinfo | str,
    *,
    now_utc_ns: int,
) -> int:
    zone = _coerce_zone(local_tz)
    selected = parse_battle_time(battle_time_text)
    now_local = datetime.fromtimestamp(now_utc_ns / 1_000_000_000, tz=UTC).astimezone(zone)
    battle_today = _combine_local(now_local.date(), selected, zone)
    prep_today = battle_today - timedelta(milliseconds=PREP_DURATION_MS)
    end_today = battle_today + timedelta(milliseconds=BATTLE_DURATION_MS)

    if now_local > end_today:
        battle_today = _combine_local(now_local.date() + timedelta(days=1), selected, zone)
    return int(battle_today.astimezone(UTC).timestamp() * 1_000_000_000)


def snapshot_for_selected_time(
    battle_time_text: str,
    local_tz: tzinfo | str,
    *,
    now_utc_ns: int,
) -> TimerSnapshot:
    battle_start_utc_ns = resolve_battle_start_utc_ns(
        battle_time_text,
        local_tz,
        now_utc_ns=now_utc_ns,
    )
    prep_start_utc_ns = battle_start_utc_ns - (PREP_DURATION_MS * 1_000_000)
    battle_end_utc_ns = battle_start_utc_ns + (BATTLE_DURATION_MS * 1_000_000)

    if now_utc_ns < prep_start_utc_ns:
        return TimerSnapshot(
            phase="WAITING",
            remaining_ms=(prep_start_utc_ns - now_utc_ns) // 1_000_000,
            battle_start_utc_ns=battle_start_utc_ns,
            prep_start_utc_ns=prep_start_utc_ns,
            battle_end_utc_ns=battle_end_utc_ns,
        )
    if now_utc_ns < battle_start_utc_ns:
        return TimerSnapshot(
            phase="PREP",
            remaining_ms=(battle_start_utc_ns - now_utc_ns) // 1_000_000,
            battle_start_utc_ns=battle_start_utc_ns,
            prep_start_utc_ns=prep_start_utc_ns,
            battle_end_utc_ns=battle_end_utc_ns,
        )
    if now_utc_ns < battle_end_utc_ns:
        return TimerSnapshot(
            phase="BATTLE",
            remaining_ms=(battle_end_utc_ns - now_utc_ns) // 1_000_000,
            battle_start_utc_ns=battle_start_utc_ns,
            prep_start_utc_ns=prep_start_utc_ns,
            battle_end_utc_ns=battle_end_utc_ns,
        )
    return TimerSnapshot(
        phase="DONE",
        remaining_ms=0,
        battle_start_utc_ns=battle_start_utc_ns,
        prep_start_utc_ns=prep_start_utc_ns,
        battle_end_utc_ns=battle_end_utc_ns,
    )


def format_timer_centiseconds(remaining_ms: int) -> str:
    total_centiseconds = max((remaining_ms + 5) // 10, 0)
    minutes, centiseconds = divmod(total_centiseconds, 6_000)
    seconds, centiseconds = divmod(centiseconds, 100)
    return f"{minutes:02d}:{seconds:02d}:{centiseconds:02d}"


# Offset bounds for the advanced-mode "offset timer". A user can ask for
# an offset of any millisecond value, but anything past ±1 hour is far
# beyond the longest meaningful timer (15 min battle, 3 min prep) and
# would clutter the UI; the upper cap also keeps the input parsing
# defensive against arbitrary integer overflow on user input. Mirrored
# in Kotlin (`SessionTimeline.kt`) and Swift (`SessionTimeline.swift`).
OFFSET_MS_LIMIT = 3_600_000
MAX_OFFSETS = 2


def format_offset_seconds(remaining_ms: int, offset_ms: int) -> str:
    """Two-digit "SS" readout for the advanced-mode offset timer.

    Given the current remaining milliseconds (countdown) and a positive
    offset in milliseconds, returns the seconds digit pair of the timer
    state ``offset_ms`` from now. Cross-platform contract: identical in
    Python (`simple_timer.py`), Kotlin (`SessionTimeline.kt`), and Swift
    (`SessionTimeline.swift`). Centisecond snap matches
    ``format_timer_centiseconds`` so a side-by-side display does not
    flicker by one centisecond between the main and offset readouts.
    """

    offsetted_ms = remaining_ms - offset_ms
    if offsetted_ms <= 0:
        return "00"
    total_centiseconds = (offsetted_ms + 5) // 10
    seconds = (total_centiseconds % 6_000) // 100
    return f"{seconds:02d}"


def snap_utc_ns_to_centisecond(now_utc_ns: int) -> int:
    return ((now_utc_ns + (NS_PER_CENTISECOND // 2)) // NS_PER_CENTISECOND) * NS_PER_CENTISECOND


def ms_until_next_centisecond(now_utc_ns: int) -> int:
    remainder_ns = now_utc_ns % NS_PER_CENTISECOND
    if remainder_ns == 0:
        return 10
    return max((NS_PER_CENTISECOND - remainder_ns + 999_999) // 1_000_000, 1)


def default_battle_time(now_local: datetime | None = None) -> str:
    now_local = now_local or datetime.now().astimezone()
    rounded = now_local.replace(second=0, microsecond=0) + timedelta(hours=1)
    rounded = rounded.replace(minute=0)
    return _format_time_option(rounded.timetz().replace(tzinfo=None))


def hour_options() -> list[str]:
    return [f"{hour:02d}" for hour in range(1, 13)]


def minute_options() -> list[str]:
    return [f"{minute:02d}" for minute in range(60)]


def _coerce_zone(local_tz: tzinfo | str) -> tzinfo:
    if isinstance(local_tz, str):
        return ZoneInfo(local_tz)
    return local_tz


def _combine_local(day: date, selected_time: time, zone: tzinfo) -> datetime:
    return datetime(
        year=day.year,
        month=day.month,
        day=day.day,
        hour=selected_time.hour,
        minute=selected_time.minute,
        tzinfo=zone,
    )


def _format_time_option(value: time) -> str:
    hour = value.hour % 12 or 12
    minute = value.minute
    suffix = "AM" if value.hour < 12 else "PM"
    return f"{hour:02d}:{minute:02d} {suffix}"
