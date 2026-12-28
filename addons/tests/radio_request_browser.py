"""Opt in with python3 addons/tests/radio_request_browser.py [--screens DIR].

Use the radio web test dependencies and the dashboard's Playwright and Chromium.
The receiver, its SQLite store and all listener names are local to this run.
"""
import argparse
import asyncio
import json
import sys
from contextlib import AsyncExitStack
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from models import SegmentKind
from test_radio_web import MultiChannelWebReceiverTests


def advance(station: MultiChannelWebReceiverTests, step: str) -> str:
    """Advance just one of two same-song requests. Browser controls never drive the station."""
    store = station.store
    request = store.db.execute(
        "SELECT id, reply_segment_id FROM listener_requests WHERE listener_name='나래' AND channel='cinema'"
    ).fetchone()
    assert request is not None
    if step == "queue":
        # Silent MPEG-1 Layer III frames, long enough to observe real media playback.
        audio = "inbox_reply.mp3"
        (store.audio_dir / audio).write_bytes((b"\xff\xfb\x90\xc0" + bytes(413)) * 500)

        def line(text: str) -> str:
            segment = store.enqueue_segment(
                channel="cinema", kind=SegmentKind.VOICE, duration=12.0, speaker="host-b",
                speaker_name="DJ Beta", text=text, audio_file=audio,
                programme_key="f" * 64, now=station.now,
            )
            segment_id = segment["id"]
            assert isinstance(segment_id, str)
            return segment_id

        # A different opening makes a jump to the first line detectable.
        opening = line("오늘의 첫 사연을 기다립니다.")
        store.start_segment(opening, station.now)
        station.now += 12
        store.finish_segment(opening, now=station.now)
        reply = line("나래 님도 오늘 하루 고생 많으셨어요. 따뜻한 저녁 보내세요.")
        answer = store.get_segment(reply)
        assert answer is not None
        store.attach_listener_request(request["id"], answer)
        return reply

    reply = request["reply_segment_id"]
    assert isinstance(reply, str)
    match step:
        case "start":
            store.start_segment(reply, station.now)
        case "finish":
            station.now += 12
            store.finish_segment(reply, now=station.now)
        case "withdraw":
            store.db.execute("UPDATE segments SET text=NULL WHERE id=?", (reply,))
        case _:
            raise AssertionError("Unknown receiver test step")
    return reply


async def exercise(screens: Path | None) -> None:
    async with AsyncExitStack() as stack:
        cases = []
        stations = {}
        for width, height in ((1440, 900), (390, 844), (320, 568)):
            station = MultiChannelWebReceiverTests()
            await station.asyncSetUp()
            stack.push_async_callback(station.asyncTearDown)
            stations[width] = station
            cases.append({"width": width, "height": height, "mobile": width < 1440, "origin": station.origin})
        browser = await asyncio.create_subprocess_exec(
            "node", Path(__file__).with_suffix(".cjs"), json.dumps(cases), *([screens] if screens else []),
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
        )
        assert browser.stdin is not None and browser.stdout is not None
        try:
            while message := await browser.stdout.readline():
                size, step = message.decode().split()
                answer = advance(stations[int(size)], step)
                browser.stdin.write((answer + "\n").encode())
                await browser.stdin.drain()
            if code := await browser.wait():
                raise SystemExit(code)
        finally:
            browser.stdin.close()
            if browser.returncode is None:
                browser.terminate()
                await browser.wait()
        for width, station in stations.items():
            rows = station.store.db.execute(
                "SELECT channel, listener_name, query_text FROM listener_requests ORDER BY rowid"
            )
            station.assertEqual(list(map(tuple, rows)), [
                ("cinema", f"손님 {width}", "신청곡"),
                ("cinema", "나래", "신청곡"),
            ])
            print(f"{width}px private receipts, exact replay and two original requests matched SQLite")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--screens", type=Path)
    asyncio.run(exercise(parser.parse_args().screens))
