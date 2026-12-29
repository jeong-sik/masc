"""Open isolated browser contexts against one disposable radio.

Run python3 -B addons/tests/radio_studio_browser.py --screens <directory>
with the radio web dependencies and dashboard Playwright. Add --browser
firefox or --browser webkit for the automatic screen journey only.
--aircheck ANNOUNCEMENT.mp3 also exercises both HLS outputs with FFmpeg,
an approved test announcement and two different calibration signals.
"""
from __future__ import annotations

import argparse
import asyncio
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from models import SegmentKind
from test_radio_web import MultiChannelWebReceiverTests


async def exercise(
    screens: Path | None, browser: str, speech: Path | None, profile: str, links: bool, stereo: bool,
) -> None:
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
        output = None
        if speech:
            from radio_output_browser import OutputExercise
            assert screens
            output = OutputExercise(station, screens, speech, profile, links=links, stereo=stereo)
        player = await asyncio.create_subprocess_exec(
            "node", Path(__file__).with_suffix(".cjs"), station.origin, browser, *([screens] if screens else []),
            *(["aircheck"] if output else []),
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
                    case b"aircheck" if output:
                        check_station(upcoming["id"], [])
                        public = await output.start()
                        player.stdin.write((public + "\n").encode())
                        await player.stdin.drain()
                        continue
                    case b"record" if output:
                        try:
                            print(await output.capture(), flush=True)
                            check_station(output.current, [])
                        except Exception:
                            # Let the browser record its observations and
                            # close its contexts before the fixture exits.
                            if player.returncode is None:
                                player.stdin.write(b"failed\n")
                                await player.stdin.drain()
                                try:
                                    await asyncio.wait_for(player.wait(), 12)
                                except TimeoutError:
                                    pass
                            raise
                        player.stdin.write(b"recorded\n")
                        await player.stdin.drain()
                        continue
                    case b"other-grant" | b"restore-grant" if output:
                        output.change_grant(message.strip() == b"restore-grant")
                        player.stdin.write(message)
                        await player.stdin.drain()
                        continue
                    case b"stage" | b"next-card" | b"clear" if output:
                        await output.stage(message.strip().decode())
                        player.stdin.write(message)
                        await player.stdin.drain()
                        continue
                    case b"revoke" if output:
                        output.profile.unlink()
                        player.stdin.write(b"revoked\n")
                        await player.stdin.drain()
                        continue
                    case b"input-end" if output:
                        # Keep the station clock just before the cut while
                        # the browser's presentation clock reaches it.
                        output.change_grant(True)
                        output.cut("approved")
                        station.now = station.air.clock() + 59.2
                        station.air.clock = lambda: station.now
                    case b"input-next" if output:
                        station.now += 1
                        output.cut("approved")
                        station.now += 2
                    case _:
                        print(message.decode().strip(), flush=True)
                        continue
                station.air.notify_change("main", "playback")
                player.stdin.write(message)
                await player.stdin.drain()
            if code := await player.wait():
                raise SystemExit(code)
        finally:
            if output:
                await output.close()
            player.stdin.close()
            if player.returncode is None:
                player.terminate()
                try:
                    await asyncio.wait_for(player.wait(), 8)
                except TimeoutError:
                    player.kill()
                    await player.wait()
        check_station(output.current if output else upcoming["id"], [])
        print("Only fixture cuts changed SQLite playout. No submissions.")
    finally:
        await station.asyncTearDown()


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--screens", type=Path)
    cli.add_argument("--browser", choices=("chromium", "firefox", "webkit"), default="chromium")
    cli.add_argument("--aircheck", type=Path, help="Approved test announcement (MP3)")
    cli.add_argument("--profile", choices=("studio", "hd", "full-hd"), default="hd", help="HLS rehearsal format")
    cli.add_argument("--stereo", action="store_true", help="Check a centred voice followed by a left-only master")
    cli.add_argument("--links", action="store_true", help="Also receive SRT and RTMP in the same rehearsal")
    args = cli.parse_args()
    if args.links and not args.aircheck:
        cli.error("--links needs --aircheck")
    if args.aircheck and not args.screens:
        cli.error("--aircheck needs --screens for the received files")
    asyncio.run(exercise(args.screens, args.browser, args.aircheck, args.profile, args.links, args.stereo))
