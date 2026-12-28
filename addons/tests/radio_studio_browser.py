"""Open two Chromium contexts against one disposable radio.

Run python3 -B addons/tests/radio_studio_browser.py --screens <directory>
with the radio web dependencies and the dashboard's Playwright and Chromium.
"""
from __future__ import annotations

import argparse
import asyncio
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from models import SegmentKind
from test_radio_web import MultiChannelWebReceiverTests


async def exercise(screens: Path | None) -> None:
    station = MultiChannelWebReceiverTests()
    await station.asyncSetUp()
    try:
        # Titles only. No audio bytes, live station, API calls or devices.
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
            "node", Path(__file__).with_suffix(".cjs"), station.origin, *([screens] if screens else []),
        )
        if code := await player.wait():
            raise SystemExit(code)
        playing = station.store.current_segment("main")
        if playing is None or playing["id"] != current["id"]:
            raise AssertionError("The video console interrupted playout")
        station.assertEqual([s["id"] for s in station.store.queued_segments("main")], [upcoming["id"]])
        station.assertEqual(station.store.count_pending_requests(), 0)
        print("SQLite kept the playing segment and its queued successor. No submission.")
    finally:
        await station.asyncTearDown()


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--screens", type=Path)
    asyncio.run(exercise(cli.parse_args().screens))
