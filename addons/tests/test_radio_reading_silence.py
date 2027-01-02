"""A presenter's programme reads after five quiet minutes (RFC #59600 §3.2, PR 3d).

Nobody but the station airs anything for `reading_after_silence_seconds`: the
station reads from the approved list. The presenter's next item takes over at
the end of the piece on air, or at once when the chapter's song is playing.
"""
from __future__ import annotations

import asyncio
from collections.abc import Callable
import hashlib
from pathlib import Path
import sys
import unittest

TESTS_DIR = Path(__file__).resolve().parent
ADDONS_DIR = TESTS_DIR.parent
RADIO_DIR = ADDONS_DIR / "radio"
for p in (str(TESTS_DIR), str(RADIO_DIR), str(ADDONS_DIR)):
    if p not in sys.path:
        sys.path.insert(0, p)

from radio_fixture import seed_request  # noqa: E402
from models import SegmentKind, SegmentStatus, TrackSource  # noqa: E402
from reading_clock import ReadingEnd  # noqa: E402
from readings import Readings, load_readings_document  # noqa: E402
from test_radio_reading_clock import present  # noqa: E402
from test_radio_reading_slot import FakeVoice, Station, kst  # noqa: E402
from voice import _atomic_write_mp3  # noqa: E402

YEAR = 2026
DAY = 15
QUIET = 300
INTRO = 8.0
OPEN = kst(DAY, 18)
BACK = "다시 돌아왔습니다."


class GatedVoice:
    """Records every line at eight seconds. The presenter's line waits for `gate`."""
    ffmpeg = None

    def __init__(self, audio_dir: Path):
        self.voice = FakeVoice(audio_dir)
        self.gate = asyncio.Event()
        self.gate.set()

    async def synthesize(self, speaker: str, text: str, *, key: str, language: str = "ko",
                         eligible: Callable[[], bool] | None = None) -> tuple[str | None, float]:
        if text == BACK:
            await self.gate.wait()
        if eligible is not None and not eligible():
            return None, 0.0
        name, _ = await self.voice.synthesize(speaker, text, key=key, language=language)
        return name, INTRO


class PresenterSilenceReadingTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.station = Station(self, None, OPEN)
        self.assertEqual(self.station.config.station.reading_after_silence_seconds, QUIET)
        self.voice = GatedVoice(self.station.store.audio_dir)
        self.station.air.voice = self.voice
        self.measurements: dict[str, float] = {}
        (self.station.data_dir / "readings").mkdir(mode=0o700)
        self.station.air.readings = self.library("unsu", [("A", 60), ("B", 70)])

    def recording(self, text: str, seconds: float) -> dict:
        data = b"ID3" + text.encode()
        digest = hashlib.sha256(data).hexdigest()
        _atomic_write_mp3(self.station.data_dir / "readings" / f"{digest}.mp3", data)
        self.measurements[f"reading-{digest}.mp3"] = float(seconds)
        return {"sha256": digest, "seconds": seconds, "text": text}

    def library(self, book_id: str, pieces: list[tuple[str, float]]) -> Readings:
        row = {
            "id": book_id, "title": book_id.title(), "author": "Hyeon Jin-geon", "author_died": 1943,
            "source_url": "https://ko.wikisource.org/wiki/example", "translation": None,
            # A one-second introduction and a four-second opening line: a book opens in five seconds.
            "intro": self.recording(f"{book_id} intro", 1), "resume": self.recording(f"{book_id} resume", 4),
            "pieces": [self.recording(text, seconds) for text, seconds in pieces],
            # Each piece is a chapter, so A closes the first block.
            "chapters": [{"start": i, "opening": self.recording(f"{book_id} chapter {i + 1}", 4)}
                         for i in range(len(pieces))],
        }
        return load_readings_document({"version": 2, "books": [row]}, self.station.data_dir,
                                      self.station.store.audio_dir, year=YEAR, measurements=self.measurements)

    def presenter_song(self):
        """A song host-a played to the end here yesterday: the block's song."""
        store, at = self.station.store, kst(DAY - 1, 19)
        store.upsert_track(track_id="songaaaaaa1", source=TrackSource.YOUTUBE, artist="Kim",
                           title="Night Song", seconds=200, now=at)
        seg = store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, duration=200.0, speaker="host-a",
                                    speaker_name="host-a", title="songaaaaaa1", track_id="songaaaaaa1",
                                    programme_key="earlier", now=at)
        present(store.start_segment(seg["id"], at))
        store.finish_segment(seg["id"], SegmentStatus.FINISHED, at + 200)

    async def at(self, ts: float) -> dict | None:
        self.station.clock.now = ts
        await self.station.air.tick()
        # Let off-air recordings and the presenter's turn run, as they do between ticks.
        for _ in range(10):
            await asyncio.sleep(0)
        return self.station.store.current_segment("main")

    async def next(self) -> dict:
        return present(await self.at(present(self.station.store.current_segment("main"))["ends_at"]))

    async def speak(self) -> dict:
        spoke = await self.station.keeper("host-a", "radio_speak", {"channel": "main", "text": BACK, "consent": True})
        self.assertFalse(spoke.get("isError"), spoke)
        return spoke

    def text(self, seg: dict | None) -> str | None:
        return seg["text"] if seg else None

    async def test_a_presenter_slot_reads_only_after_five_quiet_minutes(self):
        self.assertIsNone(await self.at(OPEN))
        self.assertIsNone(await self.at(OPEN + QUIET - 1))
        self.assertEqual(self.text(await self.at(OPEN + QUIET)), "unsu intro")
        self.assertEqual([self.text(await self.next()) for _ in range(2)], ["unsu chapter 1", "A"])

    async def test_the_quiet_minutes_count_from_the_presenters_last_words(self):
        await self.at(OPEN + 180)
        await self.speak()
        voice = present(await self.at(OPEN + 180))
        self.assertEqual((voice["speaker"], voice["text"]), ("host-a", BACK))
        self.assertIsNone(await self.at(voice["ends_at"] + QUIET - 1))
        self.assertEqual(self.text(await self.at(voice["ends_at"] + QUIET)), "unsu intro")

    async def test_configured_wait_restarts_at_the_end_of_the_presenters_line(self):
        path = self.station.data_dir / "station.toml"
        path.write_text(path.read_text().replace("[station]\n", "[station]\nreading_after_silence_seconds = 90\n", 1))
        self.station.config.reload_strict()
        self.assertIsNone(await self.at(OPEN + 89))
        await self.speak()
        voice = present(await self.at(OPEN + 89))
        self.assertEqual(voice["text"], BACK)
        self.assertIsNone(await self.at(voice["ends_at"] + 89))
        self.assertEqual(self.text(await self.at(voice["ends_at"] + 90)), "unsu intro")

    async def _guest_signoff(self, station_settings: str = "") -> float:
        path = self.station.data_dir / "station.toml"
        path.write_text(path.read_text().replace("[station]\n", f"[station]\n{station_settings}\n", 1)
                        .replace("[participants]\n", '[participants]\npanelists = ["guest-c"]\n')
                        .replace('title = "Evening Talk"', 'title = "Evening Talk"\npanelists = ["guest-c"]'))
        self.station.config.reload_strict()
        self.station.air.wired_outputs.update({"mic-host-a", "panel-guest-c"})
        self.presenter_song()
        ask = await self.station.air.speak(actor="host-a", channel="main", text="What do you hear?",
                                           consent=True, ask_guest="guest-c")
        answer = await self.station.keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask["panel_ask"]["ask_id"], "decision": "accept", "consent": True, "text": "The bass.",
        })
        self.assertFalse(answer["isError"], answer)
        reply = await self.next()
        self.assertEqual(reply["speaker"], "guest-c")
        signoff = reply["ends_at"]
        await self.at(signoff)
        return signoff

    async def test_an_unanswered_pickup_keeps_the_reading_block_off_air(self):
        signoff = await self._guest_signoff("panel_pickup_hold_seconds = 3600")
        self.assertIsNone(await self.at(signoff + QUIET))
        await self.speak()
        host = present(await self.at(signoff + QUIET))
        self.assertEqual(host["speaker"], "host-a")
        self.assertEqual(self.text(await self.at(host["ends_at"] + QUIET)), "unsu intro")

    async def test_an_expired_pickup_allows_the_reading_block_and_song(self):
        limit = QUIET + 30
        signoff = await self._guest_signoff(f"panel_pickup_hold_seconds = {limit}")
        self.assertIsNone(await self.at(signoff + limit - 1))
        self.assertEqual(self.text(await self.at(signoff + limit)), "unsu intro")
        self.assertEqual([self.text(await self.next()) for _ in range(2)], ["unsu chapter 1", "A"])
        await self.next()
        self.assertEqual((await self.next())["track_id"], "songaaaaaa1")

    async def test_a_waiting_listener_request_holds_the_reading(self):
        seed_request(self.station.store,
            channel="main", listener_name="Min", query_text="Ryuichi Sakamoto", now=OPEN + 60,
        )
        self.assertTrue(self.station.air.listener_has_priority(self.station.main(), OPEN + QUIET))
        self.assertIsNone(await self.at(OPEN + QUIET))

    async def test_the_presenter_takes_over_at_the_end_of_the_piece(self):
        self.presenter_song()
        piece = await self.first_piece()
        self.assertEqual(piece["text"], "A")
        await self.at(piece["started_at"] + 10)
        await self.speak()
        # The piece is not cut: the presenter follows it.
        self.assertEqual(present(await self.at(piece["started_at"] + 20))["id"], piece["id"])
        voice = await self.next()
        self.assertEqual((voice["speaker"], voice["text"]), ("host-a", BACK))
        play = present(self.station.store.reading_play(piece["id"]))
        self.assertIs(play.end, ReadingEnd.FINISHED)
        # The presenter took the chapter's break: five quiet minutes later the next chapter opens, without a song.
        self.assertIsNone(await self.at(voice["ends_at"] + QUIET - 1))
        self.assertEqual([self.text(await self.at(voice["ends_at"] + QUIET)), self.text(await self.next())],
                         ["unsu chapter 2", "B"])

    async def first_piece(self) -> dict:
        """After five quiet minutes: the introduction, the first chapter's opening line, then A."""
        await self.at(OPEN + QUIET)
        await self.next()
        return await self.next()

    async def song(self) -> dict:
        """After piece A the block's introduction and song. Returns the playing song."""
        self.presenter_song()
        self.assertEqual(self.text(await self.first_piece()), "A")
        intro = await self.next()
        self.assertTrue(present(intro["text"]).startswith("책을 잠시 덮고"), intro["text"])
        return intro

    def enable_newsroom(self):
        path = self.station.data_dir / "station.toml"
        path.write_text(path.read_text().replace("[participants]\n", '[participants]\nnewsroom = ["news-ed"]\n'))
        self.station.config.reload_strict()

    async def bulletin(self, text: str = "The concert opens at six.") -> dict:
        result = await self.station.keeper("news-ed", "radio_newsroom", {
            "action": "submit", "channel": "main", "kind": "bulletin", "title": "Concert",
            "body": text, "consent": True, "air_now": True,
        })
        self.assertFalse(result.get("isError"), result)
        return result["structuredContent"]["segment"]

    async def test_live_news_takes_the_reading_song_and_starts_a_fresh_quiet_period(self):
        self.enable_newsroom()
        await self.song()
        song = await self.next()
        now = song["started_at"] + 20
        await self.at(now)
        bulletin = await self.bulletin()
        current = present(self.station.store.current_segment("main"))
        self.assertEqual((current["id"], current["started_at"]), (bulletin["id"], now))
        self.assertEqual(present(self.station.store.get_segment(song["id"]))["status"], SegmentStatus.SKIPPED)
        self.assertIsNone(await self.at(current["ends_at"] + QUIET - 0.01))
        self.assertEqual(self.text(await self.at(current["ends_at"] + QUIET)), "unsu chapter 2")

    async def test_live_news_does_not_cut_a_piece_or_a_presenter_song(self):
        self.enable_newsroom()
        self.presenter_song()
        piece = await self.first_piece()
        await self.bulletin()
        self.assertEqual(present(self.station.store.current_segment("main"))["id"], piece["id"])
        self.assertEqual((await self.next())["speaker"], "news-ed")
        await self.station.air.play_track(actor="host-a", channel="main", track_id="songaaaaaa1")
        song = await self.next()
        self.assertEqual(song["speaker"], "host-a")
        await self.bulletin("The last train leaves at nine.")
        self.assertEqual(present(self.station.store.current_segment("main"))["id"], song["id"])

    async def test_a_reading_after_an_idle_call_has_one_live_fill_call(self):
        await self.at(OPEN)
        store = self.station.store
        def calls(reason):
            return [dict(row) for row in store.db.execute(
                "SELECT * FROM signals WHERE binding='mic-host-a' AND kind='radio_break_due' "
                "AND json_extract(payload_json, '$.reason')=?", (reason,))]
        idle, = calls("idle")
        # A reading must not race an outstanding call still being delivered.
        intro = present(await self.at(OPEN + QUIET))
        self.assertEqual(calls("station_fill"), [])
        store.mark_signal_delivered(idle["id"], "heard", intro["started_at"])
        body = await self.next()
        await self.next()
        fill, = calls("station_fill")
        original = self.station.air._current_fill_call("main", "host-a", present(body["programme_key"]))
        self.assertEqual(original, (body["id"], fill["id"], OPEN))

    async def test_the_song_sends_the_absent_presenter_no_script_or_break_cue(self):
        await self.song()
        song = await self.next()
        for t in range(int(song["started_at"]), int(present(song["ends_at"])), 3):
            await self.at(t)
        # A song of the presenter's own would cue a script and the next break; this one does not.
        reasons = {row[0] for row in self.station.store.db.execute(
            "SELECT json_extract(payload_json, '$.reason') FROM signals WHERE binding = 'mic-host-a' AND created_at >= ?",
            (song["started_at"],),
        )}
        self.assertLessEqual(reasons, {"station_fill"})

    async def test_a_presenter_coming_back_during_the_song_cuts_it(self):
        intro = await self.song()
        song = await self.next()
        self.assertEqual((song["kind"], song["track_id"]), (SegmentKind.TRACK, "songaaaaaa1"))
        await self.at(song["started_at"] + 30)
        await self.speak()
        voice = present(self.station.store.current_segment("main"))
        self.assertEqual((voice["speaker"], voice["started_at"]), ("host-a", song["started_at"] + 30))
        self.assertEqual(present(self.station.store.get_segment(song["id"]))["status"], SegmentStatus.SKIPPED)
        self.assertNotEqual(intro["id"], voice["id"])

    async def test_a_presenter_preparing_when_the_song_starts_still_cuts_it(self):
        intro = await self.song()
        self.voice.gate.clear()
        speaking = asyncio.create_task(self.speak())
        for _ in range(10):
            await asyncio.sleep(0)
        song = present(await self.at(intro["ends_at"]))
        self.assertEqual(song["kind"], SegmentKind.TRACK)
        self.station.clock.now = song["started_at"] + 15
        self.voice.gate.set()
        await speaking
        voice = present(self.station.store.current_segment("main"))
        self.assertEqual((voice["speaker"], voice["started_at"]), ("host-a", song["started_at"] + 15))
        self.assertEqual(present(self.station.store.get_segment(song["id"]))["status"], SegmentStatus.SKIPPED)


if __name__ == "__main__":
    unittest.main()
