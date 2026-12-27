"""Opt in with python3 addons/tests/radio_retry_browser.py [--screens DIR].

Run all screens in one Chromium with dashboard's Playwright. Each screen gets
its own loopback receiver, SQLite database and browser storage.
"""
import argparse
import asyncio
from contextlib import AsyncExitStack
import json
from pathlib import Path

from aiohttp.test_utils import TestServer, unused_port

from test_radio_web import MultiChannelWebReceiverTests, radio_web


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
        # Chromium resolves this test hostname on loopback. The browser and
        # station still check the public HTTP origin on the actual request.
        public_station = MultiChannelWebReceiverTests()
        await public_station.asyncSetUp()
        stack.push_async_callback(public_station.asyncTearDown)
        public_station._enable_voice_calls()
        port = unused_port()
        public_origin = f"http://radio.test:{port}"
        public = radio_web.build_app(
            public_station.store, public_station.config, public_station.search, public_station.air,
            allowed_origin=public_origin, local_only=False,
        )
        await stack.enter_async_context(TestServer(public, port=port))
        browser = await asyncio.create_subprocess_exec(
            "node", Path(__file__).with_suffix(".cjs"), json.dumps(cases), public_origin,
            *([screens] if screens else []), stdout=asyncio.subprocess.PIPE,
        )
        output, _ = await browser.communicate()
        if browser.returncode:
            raise SystemExit(browser.returncode)
        result = json.loads(output)
        rows = public_station.store.db.execute(
            "SELECT id, channel, listener_name, query_text, note FROM listener_requests"
        )
        public_station.assertEqual(list(map(tuple, rows)), [
            (result["public"], "cinema", "Listener", "첫 신청", "두 번째 탭"),
        ])
        signals = public_station.store.db.execute(
            "SELECT payload_json FROM signals WHERE kind = 'radio_listener_request'"
        )
        public_station.assertEqual([json.loads(row[0])["request_id"] for row in signals], [result["public"]])
        print("Public HTTP listener request and single notification matched SQLite")
        for station, case, ids in zip(stations, cases, result["local"], strict=True):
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
