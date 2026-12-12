#!/usr/bin/env python3
"""Launch an independent radio page. It stays off the air by default."""

import argparse
import os
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from aiohttp import web

from exchange import directory
from journal import Journal
from listener import Radio, application
from radio_plan import Plan
from selection import Library


def build(args):
    home = directory(args.home)
    radio = Radio(Plan.load(), directory(home / "exchange"), Library(), Journal(directory(home / "records"), "live"))
    app = application(radio, args.origin)

    async def release(_app):
        radio.journal.close()

    app.on_cleanup.append(release)
    return app


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--home", type=Path, required=True)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--origin", required=True)
    parser.add_argument("--mode", choices=("off",), default="off")
    args = parser.parse_args()
    web.run_app(build(args), host="127.0.0.1", port=args.port, access_log=None, print=None, shutdown_timeout=5)


if __name__ == "__main__":
    main()
