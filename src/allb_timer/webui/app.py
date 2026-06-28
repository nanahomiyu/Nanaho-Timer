"""pywebview application orchestrator for the WebView2 UI.

Window inventory:

* ``setup``   — framed, resizable settings window (shown at boot).
* ``overlay`` — frameless, always-on-top, non-focusable floating timer.
* ``orders``  — framed, resizable Legion Match order tracker.

Python owns: the disciplined clock, NTP sync, phase boundaries
(timezone-aware, DST-correct), order resolution, settings persistence.
JS owns: rendering, at the monitor's refresh rate, against an anchor it
fetches NTP-style over the bridge (see ``ui/src/lib/clock.ts``).
"""

from __future__ import annotations

import ctypes
import json
import logging
import os
import sys
import threading
import time
from datetime import UTC, datetime, timedelta
from pathlib import Path

import webview

from allb_timer.core.i18n import APP_NAMES, LOCALE_EN, t as i18n_t
from allb_timer.core.orders import BATTLE_DURATION_MS
from allb_timer.core.simple_timer import snapshot_for_selected_time
from allb_timer.core.sync import (
    DisciplinedClock,
    SYNC_REGION_DETECT,
    SYNC_REGION_GLOBAL,
    read_windows_timezone_key_name,
    resolve_local_iana_tz,
    resolve_provider_family,
    select_pool_by_tz,
)
from allb_timer.webui.bridge import Api
from allb_timer.webui.orders_service import OrdersService
from allb_timer.webui.sync_service import SyncService, estimate_payload
from allb_timer.windows.settings import (
    AppSettings,
    SettingsBus,
    _resolve_dst_aware_zone,
)

NS_PER_MS = 1_000_000


def reveal_poll_delays_ms() -> list[int]:
    """Front-loaded ready-poll cadence for the cold-start setup reveal.

    The setup window is created hidden and shown only once React has
    rendered into ``#root`` (the Electron ``ready-to-show`` pattern that
    kills the WebView2 white flash). The reveal latency the user perceives
    as "launch time" is therefore *bounded below* by how soon the first
    ready-check fires. A flat 200 ms poll meant a warm WebView2 that built
    the DOM in tens of ms still sat hidden for the full 200 ms before the
    first check could reveal it.

    This schedule checks fast at first (so a quick cold start is revealed
    within ~30 ms instead of 200 ms) then backs off, keeping the same ~8 s
    total safety budget for a genuinely slow/stuck start. Returned as an
    explicit list (not a generator) so the cadence is a pure, unit-testable
    value: monotonic non-decreasing, front-loaded, and ~8 s total.
    """
    fast = [30] * 6       # 180 ms: the common fast-render window
    ramp = [60] * 5       # +300 ms: a slightly slower start
    steady = [200] * 38   # +7600 ms: the long stuck-start tail
    return fast + ramp + steady  # ~8.08 s over 49 polls


# Compact overlay box at 100 % scale: the window hugs the rendered
# `MM:SS:CC` line (Inter Bold tabular at 34 px ≈ 148 px wide). The
# offsets row adds a second line below the main digits. The frontend
# derives its font sizes from the same `overlay_scale` setting, so
# window box and glyphs scale together proportionally.
OVERLAY_BASE_WIDTH = 172
# Narrower box for the "show ms" toggle OFF state: the readout drops from
# "MM:SS:CC" (8 glyphs) to "MM:SS" (5), so the box hugs the shorter line
# instead of leaving a third of itself empty. The frontend hides the
# centisecond span to match; height is unchanged so vertical centring and
# the offsets row are unaffected. 116 keeps the same side margin ratio the
# 172 box has around the full readout.
OVERLAY_BASE_WIDTH_NO_MS = 116
OVERLAY_BASE_HEIGHT = 44
OVERLAY_OFFSETS_EXTRA_HEIGHT = 18
# pywebview's create_window defaults min_size to (200, 100), which
# silently blocks the compact box and every sub-100 % scale.
OVERLAY_MIN_SIZE = (40, 16)

# Right-click popup menu for the overlay (own frameless window — the
# overlay box itself is far too small to host a menu without cropping).
# The height is only the *initial* near-correct size; the frontend measures
# its content and calls ``resize_overlay_menu`` to fit the box exactly (see
# that method). Bounds clamp a bad measurement to a sane box.
MENU_SIZE = (260, 250)
MENU_MIN_HEIGHT = 120
MENU_MAX_HEIGHT = 420

# Sized so the (compact) setup content fits with no scrolling — content
# measures ~775 logical px in the tallest locale layout.
SETUP_SIZE = (700, 850)
SETUP_MIN_SIZE = (660, 700)
ORDERS_SIZE = (1280, 800)
ORDERS_MIN_SIZE = (1020, 640)

WEBVIEW2_DOWNLOAD_URL = "https://developer.microsoft.com/microsoft-edge/webview2/"


def _enable_high_dpi() -> None:
    if sys.platform != "win32":
        return
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(2)
        return
    except Exception:
        pass
    try:
        ctypes.windll.user32.SetProcessDPIAware()
    except Exception:
        pass


def _set_high_resolution_timer(enabled: bool) -> None:
    if sys.platform != "win32":
        return
    try:
        winmm = ctypes.windll.winmm
        if enabled:
            winmm.timeBeginPeriod(1)
        else:
            winmm.timeEndPeriod(1)
    except Exception:
        pass


def _dist_path() -> Path:
    return Path(__file__).resolve().parent / "dist"


def _dpi_factor() -> float:
    """Logical-px-per-physical-px factor (1.0 at 96 DPI, 0.5 at 200 %)."""
    if sys.platform != "win32":
        return 1.0
    try:
        dpi = ctypes.windll.user32.GetDpiForSystem()
    except Exception:
        dpi = 96
    return 96 / max(dpi, 1)


def _logical_screen_size() -> tuple[int, int]:
    """Primary-monitor size in *logical* pixels.

    pywebview's ``create_window`` x/y/width/height are logical (DPI-scaled)
    coordinates, but ``webview.screens`` and ``GetSystemMetrics`` report
    *physical* pixels in a per-monitor-DPI-aware process — mixing the two
    placed the overlay half off-screen on a 200 % display.
    """
    if sys.platform != "win32":
        try:
            return webview.screens[0].width, webview.screens[0].height
        except Exception:
            return 1920, 1080
    user32 = ctypes.windll.user32
    factor = _dpi_factor()
    return (
        int(user32.GetSystemMetrics(0) * factor),
        int(user32.GetSystemMetrics(1) * factor),
    )


def _logical_screen_width() -> int:
    return _logical_screen_size()[0]


def _logical_cursor_pos() -> tuple[int, int]:
    """Mouse position in logical pixels (same space as window x/y)."""
    if sys.platform != "win32":
        return 100, 100

    class _Point(ctypes.Structure):
        _fields_ = [("x", ctypes.c_long), ("y", ctypes.c_long)]

    point = _Point()
    try:
        ctypes.windll.user32.GetCursorPos(ctypes.byref(point))
    except Exception:
        return 100, 100
    factor = _dpi_factor()
    return int(point.x * factor), int(point.y * factor)


# Name of the WebView2 browser/render processes spawned by the edgechromium
# backend. They form a tree rooted at a browser process whose parent is this
# host process.
_WEBVIEW2_PROCESS_NAME = "msedgewebview2.exe"


def _webview_descendant_pids(
    root_pid: int,
    processes: list[tuple[int, int, str]],
    target_name: str = _WEBVIEW2_PROCESS_NAME,
) -> list[int]:
    """PIDs of ``target_name`` processes descended from ``root_pid``.

    Pure helper (no syscalls) over a ``(pid, ppid, name)`` process list so
    the descendant-walk + name filter is unit-testable. ``name`` matching
    is case-insensitive; the WebView2 tree is rooted at a browser process
    whose parent is the host, with renderer/GPU/utility children below it.
    """
    children: dict[int, list[int]] = {}
    names: dict[int, str] = {}
    for pid, ppid, name in processes:
        children.setdefault(ppid, []).append(pid)
        names[pid] = name.lower()
    target = target_name.lower()
    found: list[int] = []
    seen: set[int] = set()
    stack = list(children.get(root_pid, []))
    while stack:
        pid = stack.pop()
        if pid in seen:
            continue
        seen.add(pid)
        stack.extend(children.get(pid, []))
        if names.get(pid) == target:
            found.append(pid)
    return found


def _snapshot_processes() -> list[tuple[int, int, str]]:
    """``(pid, ppid, name)`` for every process via the Toolhelp snapshot."""
    from ctypes import wintypes

    class _ProcessEntry32(ctypes.Structure):
        _fields_ = [
            ("dwSize", wintypes.DWORD),
            ("cntUsage", wintypes.DWORD),
            ("th32ProcessID", wintypes.DWORD),
            ("th32DefaultHeapID", ctypes.POINTER(ctypes.c_ulong)),
            ("th32ModuleID", wintypes.DWORD),
            ("cntThreads", wintypes.DWORD),
            ("th32ParentProcessID", wintypes.DWORD),
            ("pcPriClassBase", ctypes.c_long),
            ("dwFlags", wintypes.DWORD),
            ("szExeFile", ctypes.c_char * 260),
        ]

    kernel32 = ctypes.windll.kernel32
    # Handles are pointer-wide; the default ctypes int restype truncates a
    # 64-bit handle and corrupts every subsequent call on it.
    kernel32.CreateToolhelp32Snapshot.restype = wintypes.HANDLE
    kernel32.CreateToolhelp32Snapshot.argtypes = [wintypes.DWORD, wintypes.DWORD]
    kernel32.Process32First.argtypes = [wintypes.HANDLE, ctypes.POINTER(_ProcessEntry32)]
    kernel32.Process32Next.argtypes = [wintypes.HANDLE, ctypes.POINTER(_ProcessEntry32)]
    kernel32.CloseHandle.argtypes = [wintypes.HANDLE]

    TH32CS_SNAPPROCESS = 0x00000002
    INVALID_HANDLE_VALUE = ctypes.c_void_p(-1).value
    snapshot = kernel32.CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0)
    if not snapshot or snapshot == INVALID_HANDLE_VALUE:
        return []
    procs: list[tuple[int, int, str]] = []
    try:
        entry = _ProcessEntry32()
        entry.dwSize = ctypes.sizeof(_ProcessEntry32)
        ok = kernel32.Process32First(snapshot, ctypes.byref(entry))
        while ok:
            procs.append((
                entry.th32ProcessID,
                entry.th32ParentProcessID,
                entry.szExeFile.decode(errors="ignore"),
            ))
            ok = kernel32.Process32Next(snapshot, ctypes.byref(entry))
    finally:
        kernel32.CloseHandle(snapshot)
    return procs


def _terminate_webview_child_processes() -> None:
    """Force-terminate any WebView2 processes spawned by this host.

    pywebview disposes the WebView2 control + waits for its browser process
    to exit **only in private mode** (``edgechromium.clear_user_data``
    early-returns otherwise). We run ``private_mode=False`` for a warm
    cross-launch cache, so that teardown path is skipped and the browser
    process tree is left to a parent-death watchdog that can outlive the
    visible app by seconds — the reported "webview process left in the
    background". Reaping the tree here makes quit deterministic. The
    controls are already disposed by the time we get here (the GUI loop has
    ended), so this only mops up stragglers.
    """
    if sys.platform != "win32":
        return
    from ctypes import wintypes

    try:
        pids = _webview_descendant_pids(os.getpid(), _snapshot_processes())
        kernel32 = ctypes.windll.kernel32
        kernel32.OpenProcess.restype = wintypes.HANDLE
        kernel32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
        kernel32.TerminateProcess.argtypes = [wintypes.HANDLE, wintypes.UINT]
        kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
        PROCESS_TERMINATE = 0x0001
        for pid in pids:
            handle = kernel32.OpenProcess(PROCESS_TERMINATE, False, pid)
            if handle:
                try:
                    kernel32.TerminateProcess(handle, 0)
                finally:
                    kernel32.CloseHandle(handle)
    except Exception:
        logging.exception("webview child-process cleanup failed; continuing")


def _force_process_exit() -> None:
    """Exit the host immediately, skipping pythonnet/.NET finalization.

    After the GUI loop ends the (now window-less) host lingers ~1-2 s in
    .NET runtime finalization before the interpreter exits — long enough to
    look like the app "stays in the background". ``TerminateProcess`` on the
    current process does **not** run ``DLL_PROCESS_DETACH`` (unlike
    ``ExitProcess``/``os._exit``), so it returns the process right away.
    Safe at this point: windows are destroyed, the sync loop is stopped, and
    every settings write is synchronous (``SettingsBus``), so nothing is
    pending to flush.
    """
    if sys.platform != "win32":
        return
    from ctypes import wintypes

    logging.shutdown()
    kernel32 = ctypes.windll.kernel32
    kernel32.GetCurrentProcess.restype = wintypes.HANDLE
    kernel32.TerminateProcess.argtypes = [wintypes.HANDLE, wintypes.UINT]
    kernel32.TerminateProcess(kernel32.GetCurrentProcess(), 0)


class WebUIApp:
    def __init__(self) -> None:
        _enable_high_dpi()
        _set_high_resolution_timer(True)

        self.settings_bus = SettingsBus(AppSettings.load())
        settings = self.settings_bus.read()

        self.local_now = datetime.now().astimezone()
        # Resolve the IANA name once for regional pool selection AND the
        # timer's local-zone math; ``ZoneInfo`` keeps DST live (same
        # rationale as ``windows/settings.py``).
        self.local_iana_tz = resolve_local_iana_tz(self.local_now.tzinfo or UTC)
        self.local_tz = _resolve_dst_aware_zone(
            self.local_iana_tz, fallback=self.local_now.tzinfo or UTC,
        )
        self.clock = DisciplinedClock(
            provider_family="cloudflare-ntp",
            frame_rate_hz=120.0,
            scheduler_bound_ms=0.6,
        )
        if settings.offset_cache is not None:
            self.clock.seed_from_cache(settings.offset_cache)

        cold_start_family, steady_widen_family = self._resolve_sync_families(
            settings.sync_region,
        )
        self.sync_service = SyncService(
            clock=self.clock,
            settings_bus=self.settings_bus,
            cold_start_provider_family=cold_start_family,
            steady_widen_provider_family=steady_widen_family,
            on_estimate=self._on_sync_estimate,
        )
        self.orders_service = OrdersService(
            initial_prefs=settings.order_tracker,
            on_prefs_changed=lambda _prefs: None,  # persisted via persist_order_prefs
        )

        self.api = Api(self)
        self.windows: dict[str, webview.Window] = {}
        self.running = True
        self._overlay_pinned = True

        # Phase-boundary cache, keyed on (battle_time, local_tz). Same
        # pattern as the legacy overlay/tracker: recompute only when the
        # inputs change or the battle rolls past its end into the next
        # day's session.
        self._boundary_lock = threading.RLock()
        self._cached_key: tuple[str, object] | None = None
        self._battle_start_ns = 0
        self._prep_start_ns = 0
        self._battle_end_ns = 0

        self._dev_server = os.environ.get("NANAHO_UI_DEV", "")

    # ------------------------------------------------------------------
    # Boundaries / timezone
    # ------------------------------------------------------------------
    def _refresh_boundaries(self, now_ns: int) -> None:
        with self._boundary_lock:
            battle_time = self.settings_bus.read().battle_time
            key = (battle_time, self.local_tz)
            if self._cached_key != key or now_ns >= self._battle_end_ns:
                snap = snapshot_for_selected_time(battle_time, self.local_tz, now_utc_ns=now_ns)
                self._cached_key = key
                self._battle_start_ns = snap.battle_start_utc_ns
                self._prep_start_ns = snap.prep_start_utc_ns
                self._battle_end_ns = snap.battle_end_utc_ns

    def boundaries_payload(self) -> dict[str, object]:
        now_ns = self.clock.authoritative_utc_ns()
        # Snapshot the zone fields under the boundary lock so a tz-watch
        # transition mid-call cannot mix new-zone boundaries with an
        # old-zone offset label in one payload.
        with self._boundary_lock:
            local_tz = self.local_tz
            local_iana = self.local_iana_tz
        self._refresh_boundaries(now_ns)
        local_now = datetime.now().astimezone(local_tz)
        offset = local_now.utcoffset() or timedelta(0)
        offset_minutes = int(offset.total_seconds() // 60)
        with self._boundary_lock:
            return {
                "battleTime": self.settings_bus.read().battle_time,
                "prepStartUtcMs": self._prep_start_ns / 1e6,
                "battleStartUtcMs": self._battle_start_ns / 1e6,
                "battleEndUtcMs": self._battle_end_ns / 1e6,
                "tzLabel": self._timezone_label(offset_minutes),
                "tzIana": local_iana,
                "tzOffsetMinutes": offset_minutes,
                # What auto-detection would pick for this zone, so the UI
                # can show "Auto (Hong Kong)" and the user can tell at a
                # glance whether detection is right. Recomputed on tz
                # change (the tz-watch loop re-pushes boundaries), so it
                # tracks travel / DST like the rest of this payload.
                "detectedRegion": select_pool_by_tz(local_iana),
            }

    def _timezone_label(self, offset_minutes: int) -> str:
        sign = "+" if offset_minutes >= 0 else "-"
        hours, minutes = divmod(abs(offset_minutes), 60)
        name = "Local Timezone"
        if sys.platform == "win32":
            name = read_windows_timezone_key_name() or name
        return f"{name} • UTC{sign}{hours:02d}:{minutes:02d}"

    def current_elapsed_ms(self) -> int:
        """Battle-elapsed ms from the disciplined clock (order tracker)."""
        now_ns = self.clock.authoritative_utc_ns()
        self._refresh_boundaries(now_ns)
        with self._boundary_lock:
            elapsed = (now_ns - self._battle_start_ns) // NS_PER_MS
        return int(min(max(elapsed, 0), BATTLE_DURATION_MS))

    def _tz_watch_loop(self) -> None:
        """1 Hz OS-timezone watcher (replaces ``_maybe_refresh_local_tz``).

        Covers three cases: zone identifier change, DST offset flip under
        a live ``ZoneInfo``, and a frozen-offset fallback drifting from
        the OS offset. Any detected change rebuilds the zone, drops the
        boundary cache and re-pushes boundaries (which carry the tz label)
        to every window — including the overlay.
        """
        last_offset_minutes: int | None = None
        while self.running:
            try:
                last_offset_minutes = self._tz_watch_tick(last_offset_minutes)
            except Exception:
                logging.exception("tz watch tick failed; continuing")
            time.sleep(1.0)

    def _tz_watch_tick(self, last_offset_minutes: int | None) -> int:
        """One OS-timezone poll. Returns this tick's UTC offset in minutes
        so the caller can detect a DST flip on the next tick.

        Detects an IANA id change (travel) and a same-id offset flip (DST),
        rebuilds the zone, drops the boundary cache and re-pushes boundaries
        on any change. The DST flip is detected by comparing the raw OS
        offset across ticks; in the same-id branch the label's name is
        constant, only the offset moves, so comparing the numeric offset is
        equivalent and removes the per-tick registry read (the one
        ``resolve_local_iana_tz`` needs to spot travel).
        """
        new_local_now = datetime.now().astimezone()
        new_iana = resolve_local_iana_tz(new_local_now.tzinfo or UTC)
        offset = new_local_now.utcoffset() or timedelta(0)
        offset_minutes = int(offset.total_seconds() // 60)
        changed = False
        if new_iana != self.local_iana_tz:
            with self._boundary_lock:
                self.local_iana_tz = new_iana
                self.local_tz = _resolve_dst_aware_zone(
                    new_iana, fallback=new_local_now.tzinfo or UTC,
                )
            changed = True
        elif last_offset_minutes is not None and offset_minutes != last_offset_minutes:
            # Same identifier, offset flipped (DST). ZoneInfo timer math
            # already follows the rule; a frozen fallback does not — rebuild
            # it from the OS.
            from zoneinfo import ZoneInfo

            if not isinstance(self.local_tz, ZoneInfo):
                with self._boundary_lock:
                    self.local_tz = _resolve_dst_aware_zone(
                        new_iana, fallback=new_local_now.tzinfo or UTC,
                    )
            changed = True
        if changed:
            with self._boundary_lock:
                self._cached_key = None
            self.push("boundariesChanged", self.boundaries_payload())
        return offset_minutes

    # ------------------------------------------------------------------
    # Push channel
    # ------------------------------------------------------------------
    def push(self, event: str, payload: object, roles: tuple[str, ...] | None = None) -> None:
        message = json.dumps({"event": event, "payload": payload})
        script = f"window.__nanaho && window.__nanaho.dispatch({message})"
        for role, window in list(self.windows.items()):
            if roles is not None and role not in roles:
                continue
            try:
                window.evaluate_js(script)
            except Exception:
                # Window mid-teardown or not yet loaded — drop silently;
                # every window re-pulls full state via get_bootstrap on
                # load, so a missed push cannot strand stale UI.
                pass

    def _on_sync_estimate(self, estimate, kind: str) -> None:
        self.push("syncStatus", estimate_payload(estimate, kind=kind))

    def push_orders_state(self) -> None:
        self.push(
            "ordersState",
            self.orders_service.state_payload(self.current_elapsed_ms()),
            roles=("orders",),
        )

    def persist_order_prefs(self) -> None:
        prefs = self.orders_service.prefs_payload()

        def _apply(settings: AppSettings) -> None:
            settings.order_tracker = prefs

        self.settings_bus.mutate(_apply)

    # ------------------------------------------------------------------
    # Settings mutations (called from bridge methods, any thread)
    # ------------------------------------------------------------------
    def apply_battle_time(self, battle_time: str) -> None:
        def _apply(settings: AppSettings) -> None:
            settings.battle_time = battle_time

        self.settings_bus.mutate(_apply)
        with self._boundary_lock:
            self._cached_key = None
        self.push("boundariesChanged", self.boundaries_payload())
        self.push("settingsChanged", self.settings_bus.snapshot())

    def apply_locale(self, locale: str) -> None:
        def _apply(settings: AppSettings) -> None:
            settings.locale = locale

        self.settings_bus.mutate(_apply)
        self._apply_window_titles(locale)
        self.push("settingsChanged", self.settings_bus.snapshot())

    def _apply_window_titles(self, locale: str) -> None:
        app_name = APP_NAMES.get(locale, APP_NAMES[LOCALE_EN])
        for role, window in list(self.windows.items()):
            try:
                if role == "orders":
                    window.set_title(i18n_t("order_tracker_title", locale=locale))
                else:
                    window.set_title(app_name)
            except Exception:
                pass

    def apply_theme(self, theme: str) -> None:
        def _apply(settings: AppSettings) -> None:
            settings.theme = theme

        self.settings_bus.mutate(_apply)
        self.push("settingsChanged", self.settings_bus.snapshot())

    def apply_overlay_scale(self, scale: int, *, commit: bool = True) -> None:
        """Set the overlay scale (percent). ``commit=False`` while the
        user is mid-drag on the slider: the in-memory value changes and
        the overlay resizes live, but the JSON write waits for release."""

        def _apply(settings: AppSettings) -> None:
            settings.overlay_scale = scale

        self.settings_bus.mutate(_apply, save=commit)
        self._sync_overlay_size()
        self.push("settingsChanged", self.settings_bus.snapshot())

    def apply_advanced_mode(self, enabled: bool) -> None:
        def _apply(settings: AppSettings) -> None:
            settings.advanced_mode_enabled = enabled

        self.settings_bus.mutate(_apply)
        self._sync_overlay_size()
        self.push("settingsChanged", self.settings_bus.snapshot())

    def apply_offsets(self, offsets: list[int]) -> None:
        def _apply(settings: AppSettings) -> None:
            settings.offsets_ms = list(offsets)

        self.settings_bus.mutate(_apply)
        self._sync_overlay_size()
        self.push("settingsChanged", self.settings_bus.snapshot())

    def apply_calibration(self, calibration_ms: int, *, commit: bool = True) -> None:
        """Set the manual display-calibration nudge (ms) and push it live.

        The value is folded into the ``get_clock_utc_ms`` anchor JS polls,
        so the change reaches every timer surface on the next re-anchor
        round (the frontend forces one on ``settingsChanged`` for an
        instant update). No window resize: calibration shifts *when* the
        digits read, never the box geometry. ``commit=False`` mirrors the
        overlay-scale slider: the in-memory value changes and the timer
        shifts live while the user drags, but the JSON write waits for
        release.
        """

        def _apply(settings: AppSettings) -> None:
            settings.calibration_ms = calibration_ms

        self.settings_bus.mutate(_apply, save=commit)
        self.push("settingsChanged", self.settings_bus.snapshot())

    def apply_overlay_fps(self, overlay_fps: int) -> None:
        """Set the overlay render-rate cap (frames/sec; ``0`` = smooth).

        Pure render-cadence preference: the frontend re-keys its rAF loop
        on the new value (rAF when ``0``, a throttled ``setTimeout`` when a
        preset is chosen). No window resize and no clock re-anchor — the
        digits read the same disciplined time, just less often.
        """

        def _apply(settings: AppSettings) -> None:
            settings.overlay_fps = overlay_fps

        self.settings_bus.mutate(_apply)
        self.push("settingsChanged", self.settings_bus.snapshot())

    def apply_show_ms(self, show_ms: bool) -> None:
        """Toggle the overlay's centisecond field and resize the box.

        Off → the frontend renders ``MM:SS`` and the window box narrows to
        hug it (``_overlay_target_size`` picks the no-ms base width). The
        ``settingsChanged`` push drives the frontend re-render; the resize
        keeps the box hugging the shorter line.
        """

        def _apply(settings: AppSettings) -> None:
            settings.show_ms = show_ms

        self.settings_bus.mutate(_apply)
        self._sync_overlay_size()
        self.push("settingsChanged", self.settings_bus.snapshot())

    def _resolve_sync_families(self, sync_region: str) -> tuple[str, str]:
        """Map a ``sync_region`` override to (cold-start, steady-widen) pools.

        Cold start uses the resolved pool (detected, forced regional, or
        the global ``auto`` union). The steady-state widen target stays
        ``auto`` for ``detect``/``global`` (preserving the default
        behaviour exactly), but a *forced* regional override points it at
        that regional pool so steady-state widening never reaches GFW
        hosts for a mainland-CN user.
        """
        cold_start = resolve_provider_family(sync_region, self.local_iana_tz)
        if sync_region in (SYNC_REGION_DETECT, SYNC_REGION_GLOBAL):
            steady_widen = "auto"
        else:
            steady_widen = sync_region
        return cold_start, steady_widen

    def apply_sync_region(self, region: str) -> None:
        """Persist a Sync-region override and apply it to the live sync loop."""
        def _apply(settings: AppSettings) -> None:
            settings.sync_region = region

        self.settings_bus.mutate(_apply)
        cold_start, steady_widen = self._resolve_sync_families(region)
        self.sync_service.set_provider_families(
            cold_start=cold_start, steady_widen=steady_widen,
        )
        self.push("settingsChanged", self.settings_bus.snapshot())
        # Resync now against the chosen pool so the change is visible
        # immediately instead of waiting for the next steady-state round.
        self.sync_service.manual_resync(provider_family=cold_start)

    # ------------------------------------------------------------------
    # Windows
    # ------------------------------------------------------------------
    def _entry_url(self, role: str) -> str:
        if self._dev_server:
            return f"http://localhost:5173/{role}.html"
        return str(_dist_path() / f"{role}.html")

    def has_overlay(self) -> bool:
        return "overlay" in self.windows

    def overlay_pinned(self) -> bool:
        return self._overlay_pinned

    def _locale(self) -> str:
        return self.settings_bus.read().locale

    def create_setup_window(self) -> webview.Window:
        window = webview.create_window(
            APP_NAMES.get(self._locale(), APP_NAMES[LOCALE_EN]),
            url=self._entry_url("setup"),
            js_api=self.api,
            width=SETUP_SIZE[0],
            height=SETUP_SIZE[1],
            min_size=SETUP_MIN_SIZE,
            # Created hidden and revealed by `_reveal_setup_when_ready`
            # once React has painted, so the user never sees the WebView2
            # first-paint white frame (the reported cold-start white
            # screen). WebView2 still loads + executes the page while
            # hidden.
            hidden=True,
        )
        window.events.closed += self._on_setup_closed
        self.windows["setup"] = window
        return window

    def _overlay_target_size(self) -> tuple[int, int]:
        """Window box for the current scale + offsets-row visibility."""
        settings = self.settings_bus.read()
        scale = settings.overlay_scale / 100
        base_width = OVERLAY_BASE_WIDTH if settings.show_ms else OVERLAY_BASE_WIDTH_NO_MS
        height = OVERLAY_BASE_HEIGHT
        if settings.advanced_mode_enabled and settings.offsets_ms:
            height += OVERLAY_OFFSETS_EXTRA_HEIGHT
        return max(round(base_width * scale), 40), max(round(height * scale), 16)

    def start_overlay(self) -> None:
        """Show the floating timer (created on first use).

        The setup window stays visible alongside the overlay so the user
        can keep editing - every setup edit (battle time, show-ms, fps,
        offsets, calibration, scale) already streams to the live overlay
        via the existing ``boundariesChanged`` / ``settingsChanged``
        pushes, matching the Android live-update behaviour. The
        ``overlayStateChanged`` push drives the setup button's
        start/stop label.
        """
        width, height = self._overlay_target_size()
        if "overlay" in self.windows:
            self._sync_overlay_size()
        else:
            x = max((_logical_screen_width() - width) // 2, 0)
            window = webview.create_window(
                APP_NAMES.get(self._locale(), APP_NAMES[LOCALE_EN]),
                url=self._entry_url("overlay"),
                js_api=self.api,
                frameless=True,
                easy_drag=True,
                on_top=True,
                focus=False,
                resizable=False,
                shadow=False,
                width=width,
                height=height,
                min_size=OVERLAY_MIN_SIZE,
                x=x,
                y=10,
            )
            window.events.closed += lambda: self.windows.pop("overlay", None)
            # pywebview's winforms backend subtracts frame decorations from
            # the *creation* size even for frameless windows (observed:
            # requesting 172x62 yields a 159x26 client). ``resize()`` is
            # exact, so re-assert the target box once the window is shown.
            window.events.shown += self._sync_overlay_size
            self.windows["overlay"] = window
            self._overlay_pinned = True
        # The setup window stays visible for live editing - edits stream
        # live to the overlay. This push flips its button to "stop" and
        # is scoped to setup only (the overlay does not need it).
        self.push("overlayStateChanged", {"active": True}, roles=("setup",))

    def _sync_overlay_size(self) -> None:
        window = self.windows.get("overlay")
        if window is None:
            return
        width, height = self._overlay_target_size()
        try:
            window.resize(width, height)
        except Exception:
            logging.exception("overlay resize failed")

    def set_overlay_pinned(self, pinned: bool) -> None:
        window = self.windows.get("overlay")
        if window is None:
            return
        try:
            window.on_top = pinned
            self._overlay_pinned = pinned
        except Exception:
            logging.exception("overlay pin toggle failed")

    def open_overlay_menu(self) -> None:
        """Show the overlay's right-click menu as its own popup window.

        The overlay box is far too small to host a DOM menu (it cropped),
        so the menu gets a frameless on-top window at the cursor. It
        closes itself on blur or after any selection.
        """
        self.close_overlay_menu()
        width, height = MENU_SIZE
        cx, cy = _logical_cursor_pos()
        screen_w, screen_h = _logical_screen_size()
        x = min(max(cx - 8, 0), max(screen_w - width - 4, 0))
        y = min(max(cy - 8, 0), max(screen_h - height - 4, 0))
        window = webview.create_window(
            APP_NAMES.get(self._locale(), APP_NAMES[LOCALE_EN]),
            url=self._entry_url("menu"),
            js_api=self.api,
            frameless=True,
            easy_drag=False,
            on_top=True,
            resizable=False,
            width=width,
            height=height,
            x=x,
            y=y,
        )
        window.events.closed += lambda: self.windows.pop("menu", None)

        def _assert_menu_size() -> None:
            # Same frameless-creation decoration bug as the overlay.
            try:
                window.resize(*MENU_SIZE)
            except Exception:
                pass

        window.events.shown += _assert_menu_size
        self.windows["menu"] = window

    def resize_overlay_menu(self, height: object) -> None:
        """Fit the popup menu window to its measured content height.

        The menu's row set is fixed, but its exact pixel height is not worth
        hand-maintaining - it left an empty strip at the bottom when the
        "change battle time" row was removed. The frontend measures its
        content and calls this so the box always hugs the rows. Width stays
        fixed; a bad/out-of-range value is clamped, not trusted.
        """
        window = self.windows.get("menu")
        if window is None:
            return
        try:
            target = int(round(float(height)))
        except (TypeError, ValueError, OverflowError):
            return
        target = max(MENU_MIN_HEIGHT, min(target, MENU_MAX_HEIGHT))
        try:
            window.resize(MENU_SIZE[0], target)
        except Exception:
            logging.exception("menu resize failed")

    def close_overlay_menu(self) -> None:
        menu = self.windows.pop("menu", None)
        if menu is not None:
            try:
                menu.destroy()
            except Exception:
                pass

    def stop_overlay(self) -> None:
        """Tear down the floating timer; the setup window stays visible.

        The setup window stays visible for live editing, so this only
        destroys the overlay (and any open menu) and flips the setup
        button back to "start" via the ``overlayStateChanged`` push.
        """
        self.close_overlay_menu()
        overlay = self.windows.pop("overlay", None)
        if overlay is not None:
            try:
                overlay.destroy()
            except Exception:
                pass
        self.push("overlayStateChanged", {"active": False}, roles=("setup",))

    def open_order_tracker(self) -> None:
        existing = self.windows.get("orders")
        if existing is not None:
            try:
                existing.show()
                existing.restore()
            except Exception:
                pass
            return
        window = webview.create_window(
            i18n_t("order_tracker_title", locale=self._locale()),
            url=self._entry_url("orders"),
            js_api=self.api,
            width=ORDERS_SIZE[0],
            height=ORDERS_SIZE[1],
            min_size=ORDERS_MIN_SIZE,
        )
        window.events.closed += self._on_orders_closed
        self.windows["orders"] = window

    def _on_orders_closed(self) -> None:
        self.windows.pop("orders", None)
        # Activations are session state — closing the tracker forgets the
        # match (legacy parity); decks/recents survive via prefs.
        self.orders_service.reset()

    def _on_setup_closed(self) -> None:
        self.windows.pop("setup", None)
        self.shutdown()

    def shutdown(self) -> None:
        if not self.running:
            return
        self.running = False
        self.sync_service.stop()
        for window in list(self.windows.values()):
            try:
                window.destroy()
            except Exception:
                pass
        self.windows.clear()
        _set_high_resolution_timer(False)

    # ------------------------------------------------------------------
    def _on_started(self) -> None:
        """Runs once the GUI loop is up — start background services."""
        self.sync_service.start()
        threading.Thread(target=self._tz_watch_loop, daemon=True).start()
        self._reveal_setup_when_ready()

    def _reveal_setup_when_ready(self) -> None:
        """Eliminate the WebView2 first-paint white flash.

        The setup window is created hidden (see ``create_setup_window``);
        show it only once React has actually rendered into ``#root``. This
        is the Electron ``ready-to-show`` pattern: WebView2 still executes
        JS and builds the DOM while the host window is hidden (only
        painting is deferred), so we never expose the blank frame between
        window-show and first paint — which on a cold start could last
        seconds and was the reported "white on first launch" bug. A
        reload-based heal would race the in-progress load and make it
        oscillate white -> normal -> white; showing-when-ready cannot
        race because it only ever reveals an already-rendered page.

        Bounded: a front-loaded poll cadence (`reveal_poll_delays_ms`)
        checks fast at first then backs off over a ~8 s budget; if the page
        never renders (genuine failure) show it anyway and reload once, so
        the app can never be left invisible. The whole poll runs on ONE
        daemon thread (a `time.sleep` loop) rather than re-arming a fresh
        `threading.Timer` - and thus a new thread - for every tick.
        """

        def _ready() -> bool:
            window = self.windows.get("setup")
            if window is None:
                return False
            try:
                return bool(
                    window.evaluate_js(
                        "!!document.getElementById('root') && "
                        "document.getElementById('root').childElementCount > 0"
                    )
                )
            except Exception:
                return False

        def _run() -> None:
            for delay_ms in reveal_poll_delays_ms():
                time.sleep(delay_ms / 1000.0)
                window = self.windows.get("setup")
                if window is None:
                    return
                if _ready():
                    try:
                        window.show()
                    except Exception:
                        pass
                    return
            # Never rendered in time — reveal anyway and try one reload so a
            # stuck-blank cold start still recovers on its own.
            window = self.windows.get("setup")
            if window is None:
                return
            try:
                window.show()
                window.load_url(self._entry_url("setup"))
            except Exception:
                pass

        threading.Thread(target=_run, daemon=True).start()

    def run(self) -> None:
        self.create_setup_window()
        # Persist the WebView2 profile in a stable per-user folder instead
        # of pywebview's default private mode, which spins up a fresh
        # `%TEMP%\tmp<random>\EBWebView` profile on EVERY launch. That had
        # two costs: (1) no warm HTTP/profile cache between launches, which
        # makes the cold-start blank-frame race more likely (the reported
        # "white on first launch, fine after restart" bug), and (2) those
        # temp profiles accumulated forever. A stable profile warms the
        # cache across launches and leaves a single reused folder.
        storage_path = os.path.join(
            os.environ.get("LOCALAPPDATA") or os.path.expanduser("~"),
            "NanahoTimer",
            "webview2",
        )
        try:
            webview.start(
                func=self._on_started,
                gui="edgechromium",
                http_server=True,
                private_mode=False,
                storage_path=storage_path,
                debug=bool(os.environ.get("NANAHO_UI_DEBUG")),
            )
        except Exception as exc:
            # Most likely cause on a clean machine: missing WebView2
            # runtime. Tell the user exactly what to install — a silent
            # exit (or a raw traceback dialog) is not actionable.
            logging.exception("webview start failed")
            message = (
                "Nanaho Timer could not start its display engine.\n\n"
                "Please install the Microsoft Edge WebView2 Runtime and try again:\n"
                f"{WEBVIEW2_DOWNLOAD_URL}\n\nDetails: {exc}"
            )
            try:
                ctypes.windll.user32.MessageBoxW(0, message, "Nanaho Timer", 0x10)
            except Exception:
                pass
            raise
        finally:
            self.shutdown()
        # Reached only on a normal GUI quit (a start() failure re-raises
        # above, leaving the error log path in gui.py intact). Reap any
        # surviving WebView2 processes and exit now instead of lingering in
        # .NET finalization — both halves of the "stays in the background
        # with a webview process left" report.
        _terminate_webview_child_processes()
        _force_process_exit()


def run_webui() -> None:
    WebUIApp().run()
