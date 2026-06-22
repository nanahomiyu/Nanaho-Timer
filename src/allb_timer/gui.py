from __future__ import annotations

import ctypes
from pathlib import Path
import sys
import traceback

from allb_timer.cli import run_cli

ERROR_LOG_PATH = Path.home() / "NanahoTimer-error.log"


def _show_gui_error(message: str) -> None:
    try:
        ctypes.windll.user32.MessageBoxW(0, message, "Nanaho Timer startup error", 0x10)
    except Exception:
        pass


def _report_startup_failure(exc: BaseException) -> None:
    details = traceback.format_exc()
    ERROR_LOG_PATH.write_text(details, encoding="utf-8")
    summary = (
        f"{exc}\n\n"
        f"Full traceback was written to:\n{ERROR_LOG_PATH}\n\n"
        "If this happened after double-clicking NanahoTimer.exe, please send that log file."
    )
    _show_gui_error(summary)


def main() -> None:
    try:
        args = sys.argv[1:]
        if args:
            run_cli(args)
            return
        from allb_timer.webui.app import run_webui

        run_webui()
    except Exception as exc:
        _report_startup_failure(exc)
        raise SystemExit(1) from exc


if __name__ == "__main__":
    main()
