"""Opt in with python3 addons/tests/radio_retry_browser.py [--screens DIR].

Run all screens in one Chromium with dashboard's Playwright. Each screen gets
its own loopback receiver, SQLite database and browser storage.
"""
import argparse
import asyncio
from contextlib import AsyncExitStack
import json
from pathlib import Path

from test_radio_web import MultiChannelWebReceiverTests


async def exercise(screens):
    async with AsyncExitStack() as stack:
        cases = []
        stations = []
        for width, height in ((1280, 900), (390, 844), (320, 568)):
            station = MultiChannelWebReceiverTests()
            await station.asyncSetUp()
            stack.push_async_callback(station.asyncTearDown)
            stations.append(station)
            cases.append(dict(origin=station.origin, width=width, height=height, track=station.track["id"]))
        browser = await asyncio.create_subprocess_exec(
            "node", Path(__file__).with_suffix(".cjs"), json.dumps(cases),
            *([screens] if screens else []), stdout=asyncio.subprocess.PIPE,
        )
        output, _ = await browser.communicate()
        if browser.returncode:
            raise SystemExit(browser.returncode)
        for station, case, ids in zip(stations, cases, json.loads(output), strict=True):
            rows = station.store.db.execute(
                "SELECT id, channel, listener_name, query_text, note, track_id FROM listener_requests ORDER BY rowid"
            )
            station.assertEqual(len(set(ids)), 3)
            title = f"{station.track['artist']} - {station.track['title']}"
            station.assertEqual(
                list(map(tuple, rows)),
                [(rid, "cinema", "손님", "신청곡", "첫 줄 둘째 줄", None) for rid in ids[:2]]
                + [(ids[2], "cinema", "손님", title, "", case["track"])],
            )
            print(case["width"], "two explicit requests and one renamed catalogue selection matched SQLite")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--screens", type=Path)
    asyncio.run(exercise(parser.parse_args().screens))
