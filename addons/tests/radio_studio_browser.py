"""Open isolated browser contexts against one disposable radio.

Run python3 -B addons/tests/radio_studio_browser.py --screens <directory>
with the radio web dependencies and dashboard Playwright. Add --browser
firefox or --browser webkit for the automatic screen journey only.
"""
from __future__ import annotations

import argparse
import asyncio
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from models import SegmentKind
from test_radio_web import MultiChannelWebReceiverTests


async def exercise(screens: Path | None, browser: str) -> None:
    station = MultiChannelWebReceiverTests()
    await station.asyncSetUp()
    try:
        # The browser cannot control playout. Only this fixture crosses a cut.
        current = station.store.enqueue_segment(
            kind=SegmentKind.TRACK, speaker="host-a", duration=240.0,
            title="비가 그친 뒤의 산책", now=station.now - 70,
        )
        station.store.start_segment(current["id"], station.now - 70)
        upcoming = station.store.enqueue_segment(
            kind=SegmentKind.TRACK, speaker="host-a", duration=185.0,
            title="다음 정류장, 바다", now=station.now,
        )
        if screens is not None:
            screens.mkdir(parents=True, exist_ok=True)
        player = await asyncio.create_subprocess_exec(
            "node", Path(__file__).with_suffix(".cjs"), station.origin, browser, *([screens] if screens else []),
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
        )
        assert player.stdin is not None and player.stdout is not None

        def check_station(expected: str, queue: list[str]) -> None:
            playing = station.store.current_segment("main")
            if playing is None or playing["id"] != expected:
                raise AssertionError("The video console interrupted playout")
            station.assertEqual([s["id"] for s in station.store.queued_segments("main")], queue)
            station.assertEqual(station.store.count_pending_requests(), 0)

        voice_id: str | None = None
        try:
            while message := await player.stdout.readline():
                match message.strip():
                    case b"voice":
                        check_station(current["id"], [upcoming["id"]])
                        station.now += 170
                        station.store.finish_segment(current["id"], now=station.now)
                        # The fixture's FakeVoice creates an inert local file.
                        audio, _ = await station.voice.synthesize("host-a", "Test")
                        voice = station.store.enqueue_segment(
                            kind=SegmentKind.VOICE, speaker="host-a", speaker_name="DJ 하늘",
                            duration=90, audio_file=audio, text="Do not publish this script",
                            title="오늘 밤, 당신의 이야기", now=station.now,
                        )
                        voice_id = str(voice["id"])
                        station.store.start_segment(voice_id, station.now)
                    case b"next":
                        assert voice_id is not None
                        check_station(voice_id, [upcoming["id"]])
                        station.now += 90
                        station.store.finish_segment(voice_id, now=station.now)
                        station.store.start_segment(upcoming["id"], station.now)
                    case _:
                        print(message.decode().strip(), flush=True)
                        continue
                station.air.notify_change("main", "playback")
                player.stdin.write(message)
                await player.stdin.drain()
            if code := await player.wait():
                raise SystemExit(code)
        finally:
            player.stdin.close()
            if player.returncode is None:
                player.terminate()
                await player.wait()
        check_station(upcoming["id"], [])
        print("Only the two fixture cuts changed SQLite playout. No submissions.")
    finally:
        await station.asyncTearDown()


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--screens", type=Path)
    cli.add_argument("--browser", choices=("chromium", "firefox", "webkit"), default="chromium")
    args = cli.parse_args()
    asyncio.run(exercise(args.screens, args.browser))
