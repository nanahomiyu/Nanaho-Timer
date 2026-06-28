"""Minimal command-line front-end for Nanaho Timer.

The legacy coordinator / strict-mode CLI is gone — the simplified product
only needs a way to launch the GUI from a terminal. We keep this module
because ``gui.py`` falls through to it for any non-GUI argv (and the
PyInstaller bundle still ships a console binary for users who prefer a
terminal).
"""

from __future__ import annotations

import argparse
from typing import Sequence

from allb_timer import APP_NAME, __version__


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="nanaho_timer", description=f"{APP_NAME} CLI")
    parser.add_argument("--version", action="version", version=f"{APP_NAME} {__version__}")
    parser.add_argument(
        "--launch",
        action="store_true",
        help="Launch the Nanaho Timer window (default when no arguments are given).",
    )
    return parser


def run_cli(argv: Sequence[str] | None = None) -> None:
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.launch or (argv is None):
        from allb_timer.webui.app import run_webui

        run_webui()
        return


def main() -> None:
    run_cli()


if __name__ == "__main__":
    main()
