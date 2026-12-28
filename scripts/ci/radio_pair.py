"""Run one combined UI at a local-only, disposable HTTP station in the CI runner."""
from __future__ import annotations

import asyncio
import sys
from pathlib import Path

sys.path.insert(0, str(Path.cwd() / "addons" / "tests"))
sys.path.insert(0, str(Path.cwd() / "addons" / "radio"))

from models import SegmentKind
from test_radio_web import MultiChannelWebReceiverTests


async def exercise(script: Path, screens: Path) -> None:
    station = MultiChannelWebReceiverTests()
    await station.asyncSetUp()
    try:
        current = station.store.enqueue_segment(
            kind=SegmentKind.TRACK, speaker="host-a", duration=210, channel="main",
            title="아침 산책", now=station.now - 30,
        )
        station.store.start_segment(current["id"], station.now - 30)
        process = await asyncio.create_subprocess_exec("node", script, station.origin, screens)
        if code := await process.wait():
            raise SystemExit(code)
        admitted = station.store.db.execute(
            "SELECT channel, query_text FROM listener_requests ORDER BY rowid"
        ).fetchall()
        assert list(map(tuple, admitted)) == [("main", f"아침 산책 {n}") for n in range(3)]
        still_playing = station.store.current_segment("main")
        assert still_playing and still_playing["id"] == current["id"]
        print("Three independent browser submissions, one per engine. Station segment unchanged.")
    finally:
        await station.asyncTearDown()


if __name__ == "__main__":
    asyncio.run(exercise(Path(__file__).with_suffix(".cjs"), Path(sys.argv[1])))
