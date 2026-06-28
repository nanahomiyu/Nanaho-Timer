"""JS ⇄ Python bridge for the WebView2 UI.

One :class:`Api` instance is shared by every window. pywebview invokes
these methods on worker threads, so every settings mutation goes through
the :class:`~allb_timer.windows.settings.SettingsBus` lock and every
input is validated server-side (the frontend also validates, but the
bridge never trusts it — same defensive posture as ``AppSettings.load``).

Methods return plain JSON-able values. State that other windows must
see (sync status, boundaries, settings, orders) is *pushed* by the app
via ``window.__nanaho.dispatch(event, payload)`` — bridge methods only
return data the calling window needs immediately.
"""

from __future__ import annotations

import logging
from typing import TYPE_CHECKING

from allb_timer.core.i18n import SUPPORTED_LOCALES
from allb_timer.core.sync import SYNC_REGION_VALUES
from allb_timer.core.orders import Side
from allb_timer.core.simple_timer import (
    MAX_OFFSETS,
    OFFSET_MS_LIMIT,
    normalize_battle_time,
    sanitize_calibration_ms,
    sanitize_overlay_fps,
)
from allb_timer.webui.sync_service import estimate_payload
from allb_timer.windows.settings import (
    OVERLAY_SCALE_MAX,
    OVERLAY_SCALE_MIN,
    SUPPORTED_THEMES,
)

if TYPE_CHECKING:
    from allb_timer.webui.app import WebUIApp


def _parse_side(raw: object) -> Side | None:
    try:
        return Side(str(raw))
    except ValueError:
        return None


def _parse_order_id(raw: object) -> int | None:
    # bool is an int subclass in Python — JSON `true` would otherwise
    # slip through an isinstance(int) check and look up order id 1.
    if isinstance(raw, bool) or not isinstance(raw, int):
        return None
    return raw


def _validate_offsets(raw: object) -> list[int] | None:
    """Strictly validate a JS-supplied offsets list.

    Unlike ``_sanitize_offsets`` (which silently drops bad persisted
    entries to keep boot resilient), live user input is rejected
    outright so the UI can surface the error instead of silently
    saving a subset of what the user typed.
    """
    if not isinstance(raw, list) or len(raw) > MAX_OFFSETS:
        return None
    out: list[int] = []
    for item in raw:
        if isinstance(item, bool) or not isinstance(item, (int, float)):
            return None
        try:
            ms = int(item)
        except (ValueError, OverflowError):
            return None
        if ms != item or ms < -OFFSET_MS_LIMIT or ms > OFFSET_MS_LIMIT:
            return None
        out.append(ms)
    return out


class Api:
    def __init__(self, app: "WebUIApp") -> None:
        self._app = app

    # -- clock ----------------------------------------------------------
    def ping(self) -> int:
        return 1

    def get_clock_utc_ms(self) -> float:
        """Disciplined UTC now, in float ms. JS anchors against this
        NTP-style (half-RTT midpoint), so call overhead self-corrects.

        The manual calibration nudge is folded in here so every JS timer
        surface shifts together; the phase boundaries (served separately)
        never move. Default 0 leaves the disciplined clock untouched."""
        calibration_ms = self._app.settings_bus.read().calibration_ms
        return self._app.clock.authoritative_utc_ns() / 1e6 + calibration_ms

    # -- bootstrap / boundaries ------------------------------------------
    def get_bootstrap(self) -> dict:
        app = self._app
        return {
            "settings": app.settings_bus.snapshot(),
            "sync": estimate_payload(app.sync_service.latest_status, kind="auto"),
            "boundaries": app.boundaries_payload(),
            "overlayActive": app.has_overlay(),
            "overlayPinned": app.overlay_pinned(),
        }

    def get_boundaries(self) -> dict:
        return self._app.boundaries_payload()

    # -- settings mutations ----------------------------------------------
    def set_battle_time(self, value: object) -> dict:
        try:
            battle_time = normalize_battle_time(str(value))
        except ValueError:
            return {"ok": False, "error": "invalid_battle_time"}
        self._app.apply_battle_time(battle_time)
        return {"ok": True, "battleTime": battle_time}

    def set_locale(self, locale: object) -> dict:
        if locale not in SUPPORTED_LOCALES:
            return {"ok": False}
        self._app.apply_locale(str(locale))
        return {"ok": True}

    def set_theme(self, theme: object) -> dict:
        if theme not in SUPPORTED_THEMES:
            return {"ok": False}
        self._app.apply_theme(str(theme))
        return {"ok": True}

    def set_overlay_scale(self, scale: object, commit: object = True) -> dict:
        if isinstance(scale, bool) or not isinstance(scale, (int, float)):
            return {"ok": False}
        try:
            value = int(scale)
        except (ValueError, OverflowError):
            return {"ok": False}
        if value != scale:
            return {"ok": False}
        value = min(max(value, OVERLAY_SCALE_MIN), OVERLAY_SCALE_MAX)
        self._app.apply_overlay_scale(value, commit=bool(commit))
        return {"ok": True, "scale": value}

    def set_sync_region(self, region: object) -> dict:
        if region not in SYNC_REGION_VALUES:
            return {"ok": False}
        self._app.apply_sync_region(str(region))
        return {"ok": True}

    def set_advanced_mode(self, enabled: object) -> dict:
        self._app.apply_advanced_mode(bool(enabled))
        return {"ok": True}

    def set_offsets(self, offsets: object) -> dict:
        validated = _validate_offsets(offsets)
        if validated is None:
            return {"ok": False, "error": "offset_invalid"}
        self._app.apply_offsets(validated)
        return {"ok": True}

    def set_calibration(self, value: object, commit: object = True) -> dict:
        # Reject non-numeric / bool outright (bool is an int subclass), but
        # otherwise snap+clamp defensively rather than erroring — the slider
        # can only emit in-range multiples of the step, and a coarse manual
        # entry is better nudged to a valid value than rejected.
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            return {"ok": False}
        calibration_ms = sanitize_calibration_ms(value)
        self._app.apply_calibration(calibration_ms, commit=bool(commit))
        return {"ok": True, "calibrationMs": calibration_ms}

    def set_overlay_fps(self, value: object) -> dict:
        # Reject non-numeric / bool outright; an out-of-set value snaps to
        # the smooth default rather than erroring (the picker can only emit
        # a valid preset, but a forward-version config could carry others).
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            return {"ok": False}
        overlay_fps = sanitize_overlay_fps(value)
        self._app.apply_overlay_fps(overlay_fps)
        return {"ok": True, "overlayFps": overlay_fps}

    def set_show_ms(self, value: object) -> dict:
        show_ms = bool(value)
        self._app.apply_show_ms(show_ms)
        return {"ok": True, "showMs": show_ms}

    # -- sync -------------------------------------------------------------
    def resync(self) -> dict:
        started = self._app.sync_service.manual_resync()
        return {"ok": started}

    # -- window management -------------------------------------------------
    def start_overlay(self) -> dict:
        self._app.start_overlay()
        return {"ok": True}

    def stop_overlay(self) -> dict:
        self._app.stop_overlay()
        return {"ok": True}

    def open_order_tracker(self) -> dict:
        self._app.open_order_tracker()
        return {"ok": True}

    def overlay_set_pinned(self, pinned: object) -> dict:
        self._app.set_overlay_pinned(bool(pinned))
        return {"ok": True}

    def open_overlay_menu(self) -> dict:
        self._app.open_overlay_menu()
        return {"ok": True}

    def close_overlay_menu(self) -> dict:
        self._app.close_overlay_menu()
        return {"ok": True}

    def resize_overlay_menu(self, height: object) -> dict:
        self._app.resize_overlay_menu(height)
        return {"ok": True}

    def exit_app(self) -> dict:
        self._app.shutdown()
        return {"ok": True}

    # -- order tracker ------------------------------------------------------
    def orders_bootstrap(self) -> dict:
        app = self._app
        service = app.orders_service
        return {
            "catalog": service.catalog_payload(),
            "state": service.state_payload(app.current_elapsed_ms()),
            "boundaries": app.boundaries_payload(),
            "settings": app.settings_bus.snapshot(),
        }

    def order_activate(self, side: object, order_id: object) -> dict:
        parsed_side = _parse_side(side)
        parsed_id = _parse_order_id(order_id)
        if parsed_side is None or parsed_id is None:
            return {"ok": False}
        app = self._app
        elapsed = app.current_elapsed_ms()
        ok = app.orders_service.activate(parsed_side, parsed_id, elapsed)
        if ok:
            app.persist_order_prefs()
            app.push_orders_state()
        return {"ok": ok}

    def order_remove(self, side: object, order_id: object) -> dict:
        # The frontend confirms before calling — cancelling an active
        # order is destructive (its clicked-at time is unrecoverable).
        parsed_side = _parse_side(side)
        parsed_id = _parse_order_id(order_id)
        if parsed_side is None or parsed_id is None:
            return {"ok": False}
        ok = self._app.orders_service.remove(parsed_side, parsed_id)
        if ok:
            self._app.push_orders_state()
        return {"ok": ok}

    def order_move(self, side: object, order_id: object, elapsed_ms: object) -> dict:
        """Re-time an activation (timeline drag). The service decides the
        outcome authoritatively: 1 s snap, then an icon-cross swap (re-pack
        anchored at the side's head) or a no-overlap reposition clamp."""
        parsed_side = _parse_side(side)
        parsed_id = _parse_order_id(order_id)
        if parsed_side is None or parsed_id is None:
            return {"ok": False}
        if isinstance(elapsed_ms, bool) or not isinstance(elapsed_ms, (int, float)):
            return {"ok": False}
        try:
            ms = int(elapsed_ms)
        except (ValueError, OverflowError):
            return {"ok": False}
        ok = self._app.orders_service.move(parsed_side, parsed_id, ms)
        if ok:
            self._app.push_orders_state()
        return {"ok": ok}

    def order_undo(self) -> dict:
        ok = self._app.orders_service.undo()
        if ok:
            self._app.push_orders_state()
        return {"ok": ok}

    def order_redo(self) -> dict:
        ok = self._app.orders_service.redo()
        if ok:
            self._app.push_orders_state()
        return {"ok": ok}

    def order_clear_all(self) -> dict:
        # The frontend confirms before calling (clear-all confirm modal).
        self._app.orders_service.clear_all()
        self._app.push_orders_state()
        return {"ok": True}

    def order_set_deck(self, side: object, order_id: object, add: object) -> dict:
        parsed_side = _parse_side(side)
        parsed_id = _parse_order_id(order_id)
        if parsed_side is None or parsed_id is None:
            return {"ok": False}
        self._app.orders_service.set_deck(parsed_side, parsed_id, bool(add))
        self._app.persist_order_prefs()
        self._app.push_orders_state()
        return {"ok": True}

    def open_external(self, url: object) -> dict:
        """Open a wiki page in the default browser. Allowlisted host only."""
        text = str(url)
        if not text.startswith("https://allbdb.com/"):
            logging.warning("blocked open_external for non-allowlisted url %r", text)
            return {"ok": False}
        import webbrowser

        webbrowser.open(text)
        return {"ok": True}
