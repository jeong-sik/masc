"""One isolated receiver per case, with all Live provider traffic forbidden."""
import asyncio
from contextlib import AsyncExitStack
import json
from pathlib import Path
from unittest.mock import patch

from test_radio_web import MultiChannelWebReceiverTests, radio_web


async def exercise() -> None:
    async with AsyncExitStack() as stack:
        enabled = MultiChannelWebReceiverTests()
        disabled = MultiChannelWebReceiverTests()
        for receiver in (enabled, disabled):
            await receiver.asyncSetUp()
            stack.push_async_callback(receiver.asyncTearDown)
        enabled._enable_voice_calls()
        cases = []
        stations = []
        for width, height in ((1280, 900), (390, 844), (320, 568)):
            station = MultiChannelWebReceiverTests()
            await station.asyncSetUp()
            stack.push_async_callback(station.asyncTearDown)
            stations.append(station)
            cases.append(dict(origin=station.origin, width=width, height=height, track=station.track["id"]))
        with patch.object(radio_web.live_voice, "exchange", side_effect=AssertionError("no provider")) as provider:
            browser = await asyncio.create_subprocess_exec(
                "node", "dashboard/e2e/radio-live-merged.mjs", enabled.origin, disabled.origin, json.dumps(cases)
            )
            code = await browser.wait()
            provider.assert_not_called()
        if code:
            raise SystemExit(code)
        for station, widths in ((disabled, []), (enabled, [1280, 390, 320])):
            rows = station.store.db.execute(
                "SELECT channel, listener_name, query_text, note FROM listener_requests ORDER BY rowid"
            )
            saved = list(map(tuple, rows))
            station.assertEqual(saved, [
                ("cinema", f"청취자 {width}", "연습 신청", "직접 보냅니다") for width in widths
            ])
            print("Voice drafts matched SQLite", len(saved))
        output = Path("artifacts/dashboard/looks/requests.json").read_text()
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


asyncio.run(exercise())
