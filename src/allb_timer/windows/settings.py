"""UI-framework-free settings and timezone helpers for the Windows app.

The WebView2 UI (``allb_timer.webui``) reads and persists
``~/.nanaho_timer.json`` through this module, with no Tk-side imports.

The ``AppSettings`` single-writer contract is enforced here for the
WebView2 UI via :class:`SettingsBus` — an explicit re-entrant lock.
"""

from __future__ import annotations

import json
import logging
import os
import threading
import uuid
from dataclasses import dataclass, field
from datetime import tzinfo
from pathlib import Path
from typing import Callable
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from allb_timer.core.i18n import LOCALE_EN, SUPPORTED_LOCALES
from allb_timer.core.simple_timer import (
    MAX_OFFSETS,
    OFFSET_MS_LIMIT,
    OVERLAY_FPS_SMOOTH,
    default_battle_time,
    normalize_battle_time,
    sanitize_calibration_ms,
    sanitize_overlay_fps,
)
from allb_timer.core.sync import (
    OffsetCache,
    SYNC_REGION_DETECT,
    SYNC_REGION_VALUES,
)

APP_SETTINGS_PATH = Path.home() / ".nanaho_timer.json"

THEME_LIGHT = "light"
THEME_DARK = "dark"
THEME_SYSTEM = "system"
SUPPORTED_THEMES: tuple[str, ...] = (THEME_LIGHT, THEME_DARK, THEME_SYSTEM)

SIZE_KEYS: tuple[str, ...] = ("Small", "Medium", "Large")

# Overlay scale (percent). 100 % is the compact rendering of the legacy
# "Small" size; the legacy keys map onto the same axis so an upgraded
# config keeps the user's visual size.
OVERLAY_SCALE_MIN = 50
OVERLAY_SCALE_MAX = 300
OVERLAY_SCALE_DEFAULT = 100
_LEGACY_SIZE_TO_SCALE: dict[str, int] = {"Small": 100, "Medium": 125, "Large": 155}


def _sanitize_overlay_scale(value: object, *, fallback_size: str = "Small") -> int:
    """Coerce a persisted overlay scale into the supported percent range.

    A pre-scale config (no ``overlay_scale`` key) derives the scale from
    the legacy ``overlay_size`` so upgrades keep the chosen size.
    """
    if value is None:
        return _LEGACY_SIZE_TO_SCALE.get(fallback_size, OVERLAY_SCALE_DEFAULT)
    try:
        scale = int(value)
    except (TypeError, ValueError, OverflowError):
        return _LEGACY_SIZE_TO_SCALE.get(fallback_size, OVERLAY_SCALE_DEFAULT)
    return min(max(scale, OVERLAY_SCALE_MIN), OVERLAY_SCALE_MAX)


def _sanitize_sync_region(value: object) -> str:
    """Coerce a persisted sync-region override into a supported value.

    Unknown / missing values fall back to ``"detect"`` (auto-detect from
    the OS timezone) so a hand-edited or forward-version config can never
    pin the user to a non-existent NTP pool. Same defensive posture as
    :func:`_sanitize_overlay_scale`.
    """
    if isinstance(value, str) and value in SYNC_REGION_VALUES:
        return value
    return SYNC_REGION_DETECT


def _resolve_dst_aware_zone(iana_name: str, *, fallback: tzinfo) -> tzinfo:
    """Return a DST-aware ``ZoneInfo`` for ``iana_name`` or ``fallback``.

    The launcher needs a *live* zone for timer math: if a user leaves the
    app open across a DST transition, the wall-clock interpretation of
    "08:00 PM local" must shift with the system rule, not stay frozen at
    the offset captured at startup. ``ZoneInfo`` walks the tzdata table
    on each ``astimezone`` call; a plain ``datetime.timezone(...)`` does
    not.

    ``resolve_local_iana_tz`` may return either an IANA name (good case
    on Linux/macOS or Windows after the registry read) or the localized
    Windows display name fallback (e.g. ``"中國標準時間"``) — the latter
    is not a valid ``ZoneInfo`` key and would raise. In that case we
    fall back to the original frozen-offset ``tzinfo``: still wrong
    across DST, but no worse than the un-zoned fallback.
    """
    if not iana_name:
        return fallback
    try:
        return ZoneInfo(iana_name)
    except (ZoneInfoNotFoundError, OSError, ValueError):
        return fallback


def _sanitize_offsets(values: object) -> list[int]:
    """Coerce a stored advanced-mode offset list into safe ``list[int]``.

    Accepts anything (including ``None`` / strings / floats) and returns
    a list of at most :data:`MAX_OFFSETS` integer milliseconds, each
    clamped to ``±OFFSET_MS_LIMIT``. Invalid entries are dropped silently
    so a hand-edited or backup-restored settings file cannot crash the
    launcher boot. The ``MAX_OFFSETS`` cap is applied AFTER filtering so
    a stray bad entry early in the list doesn't push valid later
    entries out — the user's intent is preserved.
    """

    if not isinstance(values, list):
        return []
    out: list[int] = []
    for raw in values:
        if len(out) >= MAX_OFFSETS:
            break
        try:
            ms = int(raw)
        except (TypeError, ValueError, OverflowError):
            # ``OverflowError`` covers the ``int(float('inf'))`` path —
            # ``json.loads`` produces ``float('inf')`` for a hand-edited
            # settings file with a value like ``1e309``. Without
            # catching it here the exception escapes ``_sanitize_offsets``
            # and ``AppSettings.load``'s broad ``except Exception``
            # clobbers every other persisted field with the default
            # config — the user silently loses their saved settings on
            # any malformed JSON containing an overflow float.
            continue
        if ms < -OFFSET_MS_LIMIT or ms > OFFSET_MS_LIMIT:
            continue
        out.append(ms)
    return out


@dataclass(slots=True)
class AppSettings:
    battle_time: str
    overlay_size: str = "Small"
    overlay_scale: int = OVERLAY_SCALE_DEFAULT
    locale: str = LOCALE_EN
    theme: str = THEME_SYSTEM
    offset_cache: OffsetCache | None = None
    advanced_mode_enabled: bool = False
    offsets_ms: list[int] = field(default_factory=list)
    # Manual calibration: a signed millisecond nudge applied to the
    # *displayed* time (default 0 = render the disciplined clock
    # unchanged). Snapped to 5 ms and clamped to ±1 s by
    # ``sanitize_calibration_ms``. Cross-platform contract — see
    # ``core/simple_timer.py``.
    calibration_ms: int = 0
    # Overlay render-rate cap (frames/sec). ``0`` (default) renders the
    # rAF loop at the display refresh; an explicit preset throttles the
    # overlay's redraw to save power. Cross-platform contract — see
    # ``core/simple_timer.py`` (``OVERLAY_FPS_PRESETS``).
    overlay_fps: int = OVERLAY_FPS_SMOOTH
    # "Show ms" toggle for the floating overlay. Default ``True`` renders
    # the full ``MM:SS:CC``; ``False`` drops the centisecond field to
    # ``MM:SS`` and the box narrows to hug it. Cross-platform contract.
    show_ms: bool = True
    # Manual NTP "Sync region" override. ``"detect"`` (default) follows
    # the OS timezone; explicit values force a regional/global pool when
    # auto-detection is wrong. Windows-only. See ``core/sync.py``.
    sync_region: str = SYNC_REGION_DETECT
    # Order-tracker customisation (per side pinned/recent order-id lists).
    # Opaque dict here; the tracker validates the shape defensively
    # on load. ``None`` when the user has never opened the tracker.
    order_tracker: dict | None = None

    @classmethod
    def load(cls) -> "AppSettings":
        defaults = cls(battle_time=default_battle_time(), overlay_size="Small", locale=LOCALE_EN, theme=THEME_SYSTEM)
        if not APP_SETTINGS_PATH.exists():
            return defaults
        try:
            data = json.loads(APP_SETTINGS_PATH.read_text(encoding="utf-8"))
            overlay_size = str(data.get("overlay_size", defaults.overlay_size))
            if overlay_size not in SIZE_KEYS:
                overlay_size = defaults.overlay_size
            locale = str(data.get("locale", defaults.locale))
            if locale not in SUPPORTED_LOCALES:
                locale = defaults.locale
            theme = str(data.get("theme", defaults.theme))
            if theme not in SUPPORTED_THEMES:
                theme = defaults.theme
            offset_cache = OffsetCache.from_dict(data.get("offset_cache"))
            return cls(
                battle_time=normalize_battle_time(str(data.get("battle_time", defaults.battle_time))),
                overlay_size=overlay_size,
                overlay_scale=_sanitize_overlay_scale(
                    data.get("overlay_scale"), fallback_size=overlay_size,
                ),
                locale=locale,
                theme=theme,
                offset_cache=offset_cache,
                advanced_mode_enabled=bool(data.get("advanced_mode_enabled", False)),
                offsets_ms=_sanitize_offsets(data.get("offsets_ms")),
                calibration_ms=sanitize_calibration_ms(data.get("calibration_ms", 0)),
                overlay_fps=sanitize_overlay_fps(data.get("overlay_fps", OVERLAY_FPS_SMOOTH)),
                show_ms=bool(data.get("show_ms", True)),
                sync_region=_sanitize_sync_region(data.get("sync_region")),
                order_tracker=data.get("order_tracker") if isinstance(data.get("order_tracker"), dict) else None,
            )
        except Exception:
            # Log the underlying exception so a corrupted config or a
            # PermissionError (file locked by AV scanner, restricted
            # account, etc.) is visible at the next startup-error-log
            # rotation. Falling back to defaults keeps the launcher
            # bootable, which is the right tradeoff — the alternative
            # is a startup crash on first run after any unrelated
            # system-level oddity.
            logging.exception("AppSettings.load failed; falling back to defaults")
            return defaults

    def _payload(self) -> dict[str, object]:
        payload: dict[str, object] = {
            "battle_time": self.battle_time,
            "overlay_size": self.overlay_size,
            "overlay_scale": self.overlay_scale,
            "locale": self.locale,
            "theme": self.theme,
            "advanced_mode_enabled": self.advanced_mode_enabled,
            "offsets_ms": list(self.offsets_ms),
            "calibration_ms": self.calibration_ms,
            "overlay_fps": self.overlay_fps,
            "show_ms": self.show_ms,
            "sync_region": self.sync_region,
        }
        if self.offset_cache is not None:
            payload["offset_cache"] = self.offset_cache.to_dict()
        if self.order_tracker is not None:
            payload["order_tracker"] = self.order_tracker
        return payload

    def save(self) -> None:
        _atomic_write_json(APP_SETTINGS_PATH, self._payload())


def _atomic_write_json(path: Path, payload: dict[str, object]) -> None:
    """Atomic JSON write so a power-off mid-write never corrupts the config.

    Uses a per-call unique temp suffix (pid + uuid hex) instead of a
    fixed ``.tmp`` as defensive practice — the unique suffix means we
    never accumulate orphan temp files if a write fails mid-flight, and
    concurrent callers cannot collide. ``os.replace`` itself is atomic
    on Windows (NTFS) and POSIX, so concurrent successful writes
    collapse to last-writer-wins.
    """
    parent = path.parent
    parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(f"{path.suffix}.tmp.{os.getpid()}.{uuid.uuid4().hex}")
    try:
        tmp.write_text(json.dumps(payload, indent=2), encoding="utf-8")
        os.replace(tmp, path)
    except Exception:
        # If the write or replace failed for any reason, do our best
        # to clean up the orphan temp file so it doesn't accumulate
        # in the user's home directory across crashes.
        try:
            tmp.unlink()
        except OSError:
            pass
        raise


class SettingsBus:
    """Single-writer guard for ``AppSettings`` in the WebView2 UI.

    pywebview invokes bridge methods on worker threads and the sync
    daemon persists the warm-start cache from its own thread, so every
    read-modify-write of the shared ``AppSettings`` instance goes
    through :meth:`mutate`, which holds an explicit re-entrant lock
    across both the in-memory mutation and the JSON save.
    ``_atomic_write_json``'s unique temp suffix keeps the file level
    safe; the lock keeps the in-memory dataclass and its ``_payload()``
    serialisation safe.
    """

    def __init__(self, settings: AppSettings) -> None:
        self._settings = settings
        self._lock = threading.RLock()

    def read(self) -> AppSettings:
        """Return the live settings object (treat as read-only outside mutate)."""
        return self._settings

    def mutate(self, fn: Callable[[AppSettings], None], *, save: bool = True) -> None:
        """Apply ``fn`` to the settings under the lock, then persist.

        A failed save is non-fatal but is logged so field issues leave a trace.
        """
        with self._lock:
            fn(self._settings)
            if save:
                try:
                    self._settings.save()
                except OSError:
                    logging.exception("settings save failed; continuing with in-memory state")

    def snapshot(self) -> dict[str, object]:
        """Thread-safe JSON-ready copy of the current settings."""
        with self._lock:
            s = self._settings
            return {
                "battle_time": s.battle_time,
                "overlay_size": s.overlay_size,
                "overlay_scale": s.overlay_scale,
                "locale": s.locale,
                "theme": s.theme,
                "advanced_mode_enabled": s.advanced_mode_enabled,
                "offsets_ms": list(s.offsets_ms),
                "calibration_ms": s.calibration_ms,
                "overlay_fps": s.overlay_fps,
                "show_ms": s.show_ms,
                "sync_region": s.sync_region,
                "order_tracker": s.order_tracker,
            }
