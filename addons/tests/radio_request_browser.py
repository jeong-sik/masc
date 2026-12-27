"""Opt in with python3 addons/tests/radio_request_browser.py [--screens DIR].

Use the radio web test dependencies and the dashboard's Playwright and Chromium.
The receiver, its SQLite store and all listener names are local to this run.
"""
import argparse
import asyncio
import json
from pathlib import Path

from test_radio_web import MultiChannelWebReceiverTests


async def exercise(screens):
    screens_to_test = [
        dict(width=1440, height=900, mobile=False),
        dict(width=390, height=844, mobile=True),
        dict(width=320, height=568, mobile=True),
    ]
    station = MultiChannelWebReceiverTests()
    await station.asyncSetUp()
    try:
        browser = await asyncio.create_subprocess_exec(
            "node", Path(__file__).with_suffix(".cjs"), station.origin,
            json.dumps(screens_to_test), *([screens] if screens else []),
        )
        if code := await browser.wait():
            raise SystemExit(code)
        rows = station.store.db.execute(
            "SELECT channel, listener_name, query_text FROM listener_requests ORDER BY rowid"
        )
        station.assertEqual(
            list(map(tuple, rows)),
            [("cinema", f"손님 {screen['width']}", "신청곡") for screen in screens_to_test],
        )
    finally:
        await station.asyncTearDown()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--screens", type=Path)
    asyncio.run(exercise(parser.parse_args().screens))
