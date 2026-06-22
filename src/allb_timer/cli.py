"""Minimal command-line front-end for Nanaho Timer.

Prints the version on ``--version``; otherwise falls through to the GUI
entrypoint (``gui.main``). Kept as a thin module so the PyInstaller-bundled
console binary still has a cli surface even though the user-facing UI is the
WebView2 window.
"""

from __future__ import annotations

import argparse
from typing import Sequence

from allb_timer import APP_NAME, __version__


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="nanaho_timer", description=f"{APP_NAME} CLI")
    parser.add_argument("--version", action="version", version=f"{APP_NAME} {__version__}")
    return parser


def run_cli(argv: Sequence[str] | None = None) -> None:
    parser = build_parser()
    parser.parse_args(argv)


def main() -> None:
    run_cli()


if __name__ == "__main__":
    main()
