#!/usr/bin/env python3
"""Launch an independent radio page. It stays off the air by default."""

import argparse
import logging
import os
from pathlib import Path
import sys
import time

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from aiohttp import web

from air_link import Link
from exchange import directory
from journal import Journal
from listener import Radio, application
from radio_plan import Plan
from selection import Library


def local_receiver(radio, port):
    """Serve the same clock on this machine without widening the public origin."""
    async def serve(_app):
        origin = "http://127.0.0.1" if port == 80 else f"http://127.0.0.1:{port}"
        local = application(radio, origin)
        runner = web.AppRunner(local, access_log=None, shutdown_timeout=5)
        await runner.setup()
        try:
            try:
                await web.TCPSite(runner, "127.0.0.1", port).start()
            except OSError as exc:
                # The public site must still start if only the return path is busy.
                logging.error("Local radio port %d unavailable (%s)", port, exc)
            yield
        finally:
            await runner.cleanup()

    return serve


def build(args, *, clock=time.time):
    if args.local_port is not None and (args.local_port == args.port or not 1 <= args.local_port <= 65535):
        raise ValueError("Use a separate local TCP port")
    home = directory(args.home)
    archive = "rehearsal" if args.mode == "rehearsal" else "live"
    radio = Radio(Plan.load(), directory(home / "exchange"), Library(),
                  Journal(directory(home / "records"), archive), clock=clock)
    if args.mode != "off":
        radio.engine = Link(radio.journal, radio.plan, radio.folder, radio.library)
    app = application(radio, args.origin)
    if args.local_port is not None:
        app.cleanup_ctx.append(local_receiver(radio, args.local_port))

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
    parser.add_argument("--local-port", type=int, help="Also listen directly on http://127.0.0.1 at this port")
    parser.add_argument("--mode", choices=("off", "live", "rehearsal"), default="off")
    args = parser.parse_args()
    web.run_app(build(args), host="127.0.0.1", port=args.port, access_log=None, print=None, shutdown_timeout=5)


if __name__ == "__main__":
    main()
