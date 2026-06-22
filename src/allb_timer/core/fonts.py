"""Shared font resolution for the Windows Python app.

The launcher and the floating timer both call :func:`load_timer_font_family`
so the surface-level UI and the timer glyphs look identical. We prefer the
bundled Inter Bold font (identical across platforms) and fall back to a
fully monospace face so the timer never visibly jitters when digits change
width.

We never crash if the font file is missing: the download is a convenience,
not a hard requirement.
"""
from __future__ import annotations

import atexit
import ctypes
import sys
import threading
from pathlib import Path

_FONT_LOAD_LOCK = threading.Lock()
_FONT_REGISTRATION_STATE: dict[str, str] = {}
# Tracks the resolved on-disk paths we successfully registered with
# ``AddFontResourceExW`` so the matching ``RemoveFontResourceExW`` can
# release them at process exit. Without the pair the .ttf stays
# locked under PyInstaller's ``%TEMP%\_MEIxxxx`` extraction directory
# until the OS reaps it on the next reboot, leaving orphan font
# handles tied to a path PyInstaller's cleanup hook is meanwhile
# trying to delete. The result on noisy Windows installs has been a
# stale ``_MEI*`` directory growing unboundedly under ``%TEMP%``.
_REGISTERED_FONT_PATHS: list[Path] = []


def _bundled_font_dir() -> Path:
    """Return the directory that ships Inter-Bold.ttf.

    Resolves both when running from source (``src/allb_timer/assets/fonts``)
    and when running inside a PyInstaller one-folder / one-file build
    (``sys._MEIPASS/allb_timer/assets/fonts``).
    """
    module_dir = Path(__file__).resolve().parent.parent / "assets" / "fonts"
    if module_dir.exists():
        return module_dir

    meipass = getattr(sys, "_MEIPASS", None)
    if meipass is not None:
        frozen_dir = Path(meipass) / "allb_timer" / "assets" / "fonts"
        if frozen_dir.exists():
            return frozen_dir

    return module_dir


def _register_windows_font(font_path: Path) -> bool:
    """Ask GDI to load the font file for this process only.

    Using ``FR_PRIVATE`` keeps the font out of the global registry so we do
    not pollute other apps and we do not need admin rights.
    """
    try:
        gdi32 = ctypes.windll.gdi32
    except Exception:
        return False

    FR_PRIVATE = 0x10
    added = gdi32.AddFontResourceExW(ctypes.c_wchar_p(str(font_path)), FR_PRIVATE, 0)
    if added:
        _REGISTERED_FONT_PATHS.append(font_path)
    return bool(added)


def _cleanup_registered_fonts() -> None:
    """Atexit hook — pair every successful ``AddFontResourceExW`` call with
    a matching ``RemoveFontResourceExW``.

    Skipping this leaves an open handle on the file path GDI loaded the
    .ttf from. Inside a PyInstaller one-file build that path is under
    ``%TEMP%\\_MEIxxxx``; PyInstaller's cleanup hook tries to delete the
    directory on shutdown, the GDI handle blocks the unlink, and the
    directory accumulates over multiple launches. Calling
    ``RemoveFontResourceExW`` here releases the handle so PyInstaller
    can finish its cleanup atomically.

    Failures here are non-fatal — the worst case is the same orphan
    behaviour we had before this hook existed.
    """
    if sys.platform != "win32":
        return
    try:
        gdi32 = ctypes.windll.gdi32
    except Exception:
        return
    FR_PRIVATE = 0x10
    while _REGISTERED_FONT_PATHS:
        path = _REGISTERED_FONT_PATHS.pop()
        try:
            gdi32.RemoveFontResourceExW(ctypes.c_wchar_p(str(path)), FR_PRIVATE, 0)
        except Exception:
            # Best-effort. The handle leaks but the process is exiting
            # anyway — Windows will reclaim everything when the
            # process tree dies. Logging here would also be best
            # effort because the handlers may already be torn down.
            pass


atexit.register(_cleanup_registered_fonts)


def load_timer_font_family() -> str:
    """Return the font family name Tk should use for the live timer.

    The first call registers the bundled Inter Bold with the OS so Tk can
    resolve it by family name. Subsequent calls return the cached answer
    — *including* the fallback. Caching the fallback string (not
    ``None``) is essential: ``FloatingTimerWindow._apply_size`` calls
    this on every size change, so on a machine where GDI registration
    fails, not caching would re-probe ``Path.exists()`` and re-invoke
    ``AddFontResourceExW`` on every resize. Caching the fallback makes
    subsequent calls O(1).
    """
    with _FONT_LOAD_LOCK:
        cached = _FONT_REGISTRATION_STATE.get("timer")
        if cached is not None:
            return cached

        font_file = _bundled_font_dir() / "Inter-Bold.ttf"
        if font_file.exists() and sys.platform == "win32":
            if _register_windows_font(font_file):
                _FONT_REGISTRATION_STATE["timer"] = "Inter"
                return "Inter"

        # Cache the fallback too so subsequent calls short-circuit.
        # ``timer_font_is_bundled()`` distinguishes "Inter" from any
        # other cached value, so this does not lie about bundling.
        _FONT_REGISTRATION_STATE["timer"] = "Consolas"
        return "Consolas"


def load_ui_font_family() -> str:
    """Return the font family name Tk should use for body / UI text.

    On Windows, prefer **Segoe UI** for *all* UI body text, including
    the title. Inter is a Latin-only typeface; it carries no CJK
    glyphs, so when the launcher renders ``七保計時器`` /
    ``七保计时器`` / ``七保タイマー`` against an ``Inter`` family Tk
    asks GDI for substitution and Uniscribe routes to a generic
    fallback that bypasses Microsoft's curated ClearType-tuned
    chain (``Microsoft YaHei UI`` for zh-CN, ``Microsoft JhengHei
    UI`` for zh-Hant, ``Yu Gothic UI`` for ja). At 1080p 100%
    scaling the resulting CJK rendering is visibly soft —
    especially against the dense strokes in 體 / 計 / 灣.
    Selecting ``Segoe UI`` directly funnels the same CJK text into
    Microsoft's hinted fallback path, which renders crisply at all
    DPI. Latin glyphs in ``Segoe UI`` are also Windows 11's native
    look, which is what users expect from a Windows app's chrome.

    The bundled Inter is reserved for the timer surface (where
    every glyph rendered is a digit or colon, all present in Inter,
    and tabular advance widths matter). It is also still used as a
    last-resort UI fallback on non-Windows systems where Segoe UI
    is unavailable.
    """
    with _FONT_LOAD_LOCK:
        cached = _FONT_REGISTRATION_STATE.get("ui")
        if cached is not None:
            return cached

        if sys.platform == "win32":
            _FONT_REGISTRATION_STATE["ui"] = "Segoe UI"
            return "Segoe UI"

        # Non-Windows: production ships only Windows (PyInstaller),
        # Android, and Apple — none of which uses this code path. The
        # remaining caller is the developer running ``python -m
        # allb_timer.gui`` on macOS or Linux. ``Helvetica`` (or the
        # system substitute fontconfig picks for it) handles all four
        # supported UI locales (en, zh-Hant, zh-Hans, ja) via
        # fontconfig / Core Text fallback chains. Only Inter-Bold ships
        # in release artifacts; Inter-Regular is not bundled.
        _FONT_REGISTRATION_STATE["ui"] = "Helvetica"
        return "Helvetica"


def timer_font_is_bundled() -> bool:
    """True if the bundled Inter .ttf was found and successfully registered.

    Used by the launcher to show a subtle ``Font: Inter`` / ``Font: system``
    indicator so the user knows whether pixel-identical cross-platform
    appearance is in effect.
    """
    # Force resolution so the cache is populated before we read it.
    load_timer_font_family()
    return _FONT_REGISTRATION_STATE.get("timer") == "Inter"
