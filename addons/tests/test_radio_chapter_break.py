"""Between two chapters: an ad, eight bars of the signal, a song (RFC #60115 §3).

The playout history decides how far a break has come. A part that started is
never aired again, and an hourly ad or campaign stands for the break's ad.
"""
from __future__ import annotations

import asyncio
import hashlib
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import patch

TESTS_DIR = Path(__file__).resolve().parent
ADDONS_DIR = TESTS_DIR.parent
RADIO_DIR = ADDONS_DIR / "radio"
for p in (str(TESTS_DIR), str(RADIO_DIR), str(ADDONS_DIR)):
    if p not in sys.path:
        sys.path.insert(0, p)

from chapter_break import AiredSegment, BreakPart, open_break  # noqa: E402
from models import ControlCommand, SegmentKind  # noqa: E402
from station_breaks import Rotation, StationBreaks, StationClip  # noqa: E402
from store import RadioStore  # noqa: E402
from test_radio_reading_clock import present  # noqa: E402
from test_radio_reading_slot import kst  # noqa: E402
from test_radio_reading_song import DAY, ReadingSongCase, SongVoice  # noqa: E402

SPOT, TRACK, VOICE = SegmentKind.SPOT, SegmentKind.TRACK, SegmentKind.VOICE
AD = 12.0
# Eight bars of 96 bpm in 4/4.
SIGNAL = 20.0
# The first chapter ends 185 seconds after it opens.
CHAPTER = 185
SONG_INTRO = "책을 잠시 덮고"


def aired(kind: SegmentKind = SPOT, *, speaker: str = "station", ends_at: float = 0.0,
          category: str | None = None, purpose: str | None = None) -> AiredSegment:
    return AiredSegment(kind, speaker, ends_at, category, purpose)


class OpenBreakTest(unittest.TestCase):
    def part(self, *segments: AiredSegment) -> BreakPart | None:
        current = open_break("piece", 100.0, segments)
        return current and current.part

    def test_each_part_that_started_leaves_the_next(self):
        ad, campaign = aired(category="ad"), aired(category="campaign")
        signal = aired(category="signal", purpose="reading_break")
        for segments, part in (
            ((), BreakPart.AD), ((ad,), BreakPart.SIGNAL), ((campaign,), BreakPart.SIGNAL),
            ((signal,), BreakPart.SONG), ((ad, signal), BreakPart.SONG),
            # An hourly ad after the signal does not go back to it.
            ((signal, ad), BreakPart.SONG),
            # A notice fills time. A presenter's signal is not this break's.
            ((aired(category="bumper"),), BreakPart.AD), ((aired(category="signal", purpose="transition"),), BreakPart.AD),
        ):
            with self.subTest(segments=segments):
                self.assertEqual(self.part(*segments), part)

    def test_a_song_or_anyone_else_ends_the_break(self):
        self.assertIsNone(self.part(aired(category="ad"), aired(TRACK)))
        self.assertIsNone(self.part(aired(VOICE, speaker="host-a")))

    def test_an_ad_extends_the_time_to_record_the_introduction_and_the_signal_does_not(self):
        ad = aired(category="ad", ends_at=112.0)
        signal = aired(category="signal", purpose="reading_break", ends_at=132.0)
        for segments, deadline in (((), 100.0), ((ad,), 112.0), ((ad, signal), 112.0), ((signal,), 100.0)):
            with self.subTest(segments=segments):
                self.assertEqual(present(open_break("piece", 100.0, segments)).song_deadline, deadline)


def ad_clip(name: str, *, kind: str = "ad", minute: int = 40, seconds: float = AD) -> StationClip:
    return StationClip(name, f"{name} message", f"station-{name.lower()}.mp3", seconds, None,
                       Rotation(kind, start=kst(DAY - 1, 0), end=kst(DAY + 1, 23), minute=minute))


class ChapterBreakAirTest(ReadingSongCase):
    async def asyncSetUp(self):
        await super().asyncSetUp()
        self.aired("songaaaaaa1", kst(DAY - 1, 19), title="Night Song")

    def reel(self, *ads: StationClip):
        clips = [StationClip("Station ID", "Station ID", "station-id.mp3", 9, None),
                 StationClip("Our music", "Station original", "station-music.mp3", 34, 5, Rotation("original")), *ads]
        for clip in clips:
            (self.station.store.audio_dir / clip.filename).write_bytes(b"ID3" + clip.filename.encode())
        self.station.air.breaks = StationBreaks(self.station.store.audio_dir, clips)

    async def signal(self, *, channel: str = "main"):
        # Frame-aligned silence, 30 seconds long: longer than eight bars.
        data = (bytes.fromhex("fffb9000") + bytes(413)) * 1150
        digest = hashlib.sha256(data).hexdigest()
        folder = self.station.data_dir / "programme-music"
        folder.mkdir(mode=0o700, exist_ok=True)
        (folder / f"{digest}.mp3").write_bytes(data)
        (self.station.data_dir / "programme-music.toml").write_text(
            f'station_owned = true\n[[signal]]\nchannel = "{channel}"\ntitle = "Night signal"\nbpm = 96\n'
            f'sha256 = "{digest}"\n')
        await self.station.air.music.refresh()

    def label(self, seg: dict | None) -> str | None:
        if seg is None:
            return None
        if seg["kind"] == TRACK:
            return "song"
        if (seg["text"] or "").startswith(SONG_INTRO):
            return "song intro"
        return seg["text"] or seg["title"]

    async def labels(self, count: int) -> list[str | None]:
        return [self.label(await self.next()) for _ in range(count)]

    def play(self, seg: dict) -> tuple:
        return tuple(present(self.station.store.db.execute(
            "SELECT category, slot, purpose FROM station_plays WHERE segment_id=?", (seg["id"],)).fetchone()))

    def hint(self) -> tuple[str, str] | None:
        air, st = self.station.air, self.station.config.station
        current = present(self.station.store.current_segment("main"))
        return air.next_station_voice(st.channel("main"), st, self.station.clock.now, current)

    async def hinted_next(self) -> dict:
        """The next segment, after checking that receivers were told its ID and file five seconds before."""
        current = present(self.station.store.current_segment("main"))
        self.assertEqual(present(await self.at(current["ends_at"] - 5))["id"], current["id"])
        hint = self.hint()
        following = await self.next()
        self.assertEqual(hint, (following["id"], following["audio_file"]), self.label(following))
        return following

    async def test_a_chapter_gives_way_to_an_ad_the_signal_and_a_song_then_the_next_chapter(self):
        self.reel(ad_clip("Sponsor"))
        await self.signal()
        await self.read_block(kst(DAY, 0))
        ad = await self.hinted_next()
        self.assertEqual((ad["title"], ad["started_at"], self.fills(ad)), ("Sponsor", kst(DAY, 0) + CHAPTER, (1, 0)))
        self.assertEqual(self.play(ad), ("ad", None, "transition"))
        signal = await self.hinted_next()
        self.assertEqual((signal["title"], self.play(signal)), ("Night signal", ("signal", None, "reading_break")))
        self.assertAlmostEqual(signal["ends_at"] - signal["started_at"], SIGNAL)
        intro = await self.hinted_next()
        self.assertEqual(intro["text"], "책을 잠시 덮고 노래 한 곡 듣겠습니다. Kim의 Night Song.")
        song = await self.next()
        self.assertEqual(song["track_id"], "songaaaaaa1")
        self.assertEqual((await self.hinted_next())["text"], "unsu chapter 2")
        self.assertEqual(await self.labels(1), ["D"])

    async def test_parts_the_station_lacks_are_left_out(self):
        for parts, expected in (("signal", ["Night signal", "song intro", "song"]),
                                ("ad", ["Sponsor message", "song intro", "song"])):
            with self.subTest(parts=parts):
                await self.open(kst(DAY, 0))
                self.aired("songaaaaaa1", kst(DAY - 1, 19))
                self.reel(*((ad_clip("Sponsor"),) if parts == "ad" else ()))
                if parts == "signal":
                    await self.signal()
                await self.read_block(kst(DAY, 0))
                self.assertEqual(await self.labels(4), [*expected, "unsu chapter 2"])

    async def test_without_a_song_the_signal_stays_off_the_air(self):
        self.reel(ad_clip("Sponsor"))
        await self.signal()
        self.voice.fail = True
        await self.read_block(kst(DAY, 0))
        self.assertEqual(await self.labels(3), ["Sponsor message", "unsu chapter 2", "D"])

    async def test_a_signal_for_another_channel_does_not_air(self):
        self.reel()
        await self.signal(channel="lounge")
        await self.read_block(kst(DAY, 0))
        self.assertEqual(await self.labels(2), ["song intro", "song"])

    async def test_the_ad_that_waited_longest_airs_and_takes_no_hourly_turn(self):
        store = self.station.store
        self.reel(ad_clip("First"), ad_clip("Second"), ad_clip("Third"))
        # The hourly clock aired the second one at eight last evening and the first at nine.
        for name, at in (("second", kst(DAY - 1, 20)), ("first", kst(DAY - 1, 21))):
            seg = store.enqueue_segment(channel="main", kind=SPOT, duration=AD, speaker="station", title=name,
                                        audio_file=f"station-{name}.mp3", programme_key="earlier", now=at)
            store.record_station_play(present(store.start_segment(seg["id"], at)), "ad", at, None)
            store.finish_segment(seg["id"], now=at + AD)
        await self.read_block(kst(DAY, 0))
        titles = [(await self.next())["title"]]
        await self.labels(2)  # song introduction and song
        self.assertEqual(await self.labels(4), ["unsu chapter 2", "D", "E", "F"])
        titles.append((await self.next())["title"])
        # The one that never aired, then the one aired longest ago, wherever it aired.
        self.assertEqual(titles, ["Third", "Second"])
        # Nothing here counts for the hourly ads.
        self.assertEqual(store.last_station_slot("main"), kst(DAY - 1, 21))
        self.assertEqual(store.recent_timed_starts("main", kst(DAY - 1, 0)),
                         {"station-second.mp3": kst(DAY - 1, 20), "station-first.mp3": kst(DAY - 1, 21)})
        self.assertEqual(store.recent_station_starts("main", music=False), ["station-second.mp3", "station-first.mp3"])

    async def test_an_hourly_spot_at_the_chapters_end_is_the_breaks_ad(self):
        for kind in ("ad", "campaign"):
            with self.subTest(kind=kind):
                await self.open(kst(DAY, 0) + 55)
                self.aired("songaaaaaa1", kst(DAY - 1, 19))
                # From 00:00:55 the chapter ends at 00:04:00, the spot's minute.
                self.reel(ad_clip("Hourly", kind=kind, minute=4), ad_clip("Other"))
                await self.signal()
                await self.read_block(kst(DAY, 0) + 55)
                self.assertEqual(await self.labels(5), ["Hourly message", "Night signal", "song intro", "song", "unsu chapter 2"])

    async def test_just_before_an_hourly_spot_nothing_follows_the_chapter_ad_so_it_waits(self):
        # The chapter ends at 00:03:05. The spot's minute is 00:04: the 64-second unit of chapter 2 does not fit.
        self.reel(ad_clip("Hourly", kind="campaign", minute=4), ad_clip("Other"))
        await self.signal()
        await self.read_block(kst(DAY, 0))
        seen = []
        while (seg := await self.next())["title"] == "Station ID":
            seen.append(seg)
        self.assertTrue(seen)
        self.assertEqual((seg["title"], seg["started_at"] >= kst(DAY, 0, 4)), ("Hourly", True))
        self.assertEqual(await self.labels(4), ["Night signal", "song intro", "song", "unsu chapter 2"])

    async def test_a_chapter_that_fits_before_the_hourly_spot_only_without_an_ad_opens_at_once(self):
        # 70 seconds are left. The next chapter's first unit takes 64, an ad 12.
        await self.open(kst(DAY, 0) + 45)
        self.reel(ad_clip("Hourly", kind="campaign", minute=5), ad_clip("Other"))
        await self.read_block(kst(DAY, 0) + 45)
        self.assertEqual(await self.labels(2), ["unsu chapter 2", "D"])
        self.assertEqual((await self.next())["title"], "Station ID")

    async def test_at_the_end_of_the_programme_an_ad_airs_though_nothing_fits_after_it(self):
        # Forty seconds are left, and no hourly spot comes in them.
        start = kst(DAY, 2) - CHAPTER - 40
        await self.open(start)
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        self.reel(ad_clip("Sponsor", minute=20))
        await self.read_block(start)
        self.assertEqual(await self.labels(1), ["Sponsor message"])

    async def test_a_song_without_room_for_the_signal_airs_alone(self):
        # 185 seconds remain at the chapter's end: the introduction and a 177-second song exactly.
        await self.open(kst(DAY, 2) - 2 * CHAPTER)
        self.aired("songaaaaaa1", kst(DAY - 1, 19), seconds=177)
        self.reel()
        await self.signal()
        await self.read_block(kst(DAY, 2) - 2 * CHAPTER)
        self.assertEqual(await self.labels(2), ["song intro", "song"])
        self.assertEqual(present(self.station.store.current_segment("main"))["ends_at"], kst(DAY, 2))

    async def test_a_recording_finished_during_the_ad_is_in_time_and_one_finished_after_it_is_not(self):
        for late, expected in ((-1.0, ["Night signal", "song intro", "song"]), (0.0, ["Night signal", "song intro", "song"]),
                               (0.1, ["unsu chapter 2", "D", "E"])):
            with self.subTest(late=late):
                await self.open(kst(DAY, 0))
                self.aired("songaaaaaa1", kst(DAY - 1, 19))
                self.reel(ad_clip("Sponsor"))
                await self.signal()
                release, record = asyncio.Event(), self.voice.synthesize

                async def delayed(*args, **kwargs):
                    result = await record(*args, **kwargs)
                    await release.wait()
                    return result

                with patch.object(self.voice, "synthesize", delayed):
                    await self.read_block(kst(DAY, 0))
                    ad = await self.next()
                    self.assertEqual(ad["title"], "Sponsor")
                    self.station.clock.now = ad["ends_at"] + late
                    release.set()
                    for _ in range(10):
                        await asyncio.sleep(0)
                    first = await self.at(max(ad["ends_at"], ad["ends_at"] + late))
                self.assertEqual([self.label(first), *await self.labels(2)], expected)

    async def test_the_voice_the_station_chose_introduces_the_song(self):
        with (self.station.data_dir / "station.toml").open("a") as station:
            station.write('\n[participants.speech.station]\nmodels = ["supertonic"]\n')
        self.station.config.reload_strict()
        self.station.air.dialogue_voice = chosen = SongVoice(self.station.store.audio_dir)
        self.reel(ad_clip("Sponsor"))
        await self.signal()
        await self.read_block(kst(DAY, 0))
        self.assertEqual(await self.labels(4), ["Sponsor message", "Night signal", "song intro", "song"])
        self.assertEqual((len(chosen.calls), self.voice.calls), (1, []))

    async def test_a_restart_during_the_ad_goes_on_to_the_signal_and_the_same_song(self):
        self.reel(ad_clip("Sponsor"), ad_clip("Other"))
        await self.signal()
        await self.read_block(kst(DAY, 0))
        ad = await self.next()
        self.assertEqual(present(await self.reboot(ad["started_at"] + 3))["id"], ad["id"])
        self.assertEqual(await self.labels(4), ["Night signal", "song intro", "song", "unsu chapter 2"])

    async def test_a_restart_during_the_signal_repeats_no_part(self):
        self.reel(ad_clip("Sponsor"), ad_clip("Other"))
        await self.signal()
        await self.read_block(kst(DAY, 0))
        await self.next()
        signal = await self.next()
        self.assertEqual(present(await self.reboot(signal["started_at"] + 3))["id"], signal["id"])
        # The introduction's recording is not kept across a restart yet, and a new one would come too late.
        self.assertEqual(len(self.voice.calls), 1)
        self.assertEqual(await self.labels(2), ["unsu chapter 2", "D"])

    async def test_a_song_its_introduction_leaves_no_room_before_an_hourly_spot_follows_the_spot(self):
        # Sixty seconds are left at the chapter's end: enough for the 55-second song, not with its eight-second line.
        await self.open(kst(DAY, 0) + 55)
        self.aired("songaaaaaa1", kst(DAY - 1, 19), seconds=55)
        self.reel(ad_clip("Hourly", kind="campaign", minute=5))
        await self.read_block(kst(DAY, 0) + 55)
        while (seg := await self.next())["title"] == "Station ID":
            pass
        self.assertEqual(self.label(seg), "Hourly message")
        self.assertEqual(await self.labels(3), ["song intro", "song", "unsu chapter 2"])

    async def test_a_skipped_ad_is_not_replaced(self):
        self.reel(ad_clip("Sponsor"), ad_clip("Other"))
        await self.signal()
        await self.read_block(kst(DAY, 0))
        ad = await self.next()
        await self.station.air.control(actor=None, command=ControlCommand.SKIP, channel="main", now=ad["started_at"] + 2)
        self.assertEqual(self.label(await self.at(ad["started_at"] + 2)), "Night signal")

    async def test_a_song_withdrawn_during_the_signal_is_not_introduced(self):
        self.reel()
        await self.signal()
        await self.read_block(kst(DAY, 0))
        self.assertEqual(self.label(await self.next()), "Night signal")
        self.exclude_reading_video("songaaaaaa1")
        self.assertEqual(await self.labels(2), ["unsu chapter 2", "D"])

    async def test_the_signal_opens_every_break_of_the_night_and_stays_free_for_presenters(self):
        path = self.station.data_dir / "station.toml"
        path.write_text(path.read_text().replace(
            "[station]\n", "[station]\none_play_per_day = true\nsong_cooldown_hours = 30\n", 1))
        self.station.config.reload_strict()
        await self.open_songs()
        self.reel()
        await self.signal()
        await self.read_block(kst(DAY, 0))
        self.assertEqual(await self.labels(3), ["Night signal", "song intro", "song"])
        self.assertEqual(await self.labels(4), ["unsu chapter 2", "D", "E", "F"])
        self.assertEqual(await self.labels(3), ["Night signal", "song intro", "song"])
        air, st, now = self.station.air, self.station.config.station, self.station.clock.now
        self.assertEqual(self.station.store.station_music_since("main", kst(DAY, 0), now + 1, now), [])
        signals = [t for t in self.station.store.song_start_times("main", kst(DAY, 0), now + 1)]
        self.assertEqual(len(signals), 2)  # the two songs
        self.assertIsNotNone(air._available_signal(st.channel("main"), st, now, "evening"))

    async def open_songs(self):
        # Both outside the 30-hour rest, inside the week.
        self.aired("songaaaaaa1", kst(DAY - 3, 19))
        self.aired("songaaaaaa2", kst(DAY - 3, 20))
        # The song from setUp aired again last evening and still rests.
        self.station.store.db.execute("DELETE FROM track_air_credits WHERE segment_id IN "
                                      "(SELECT id FROM segments WHERE started_at=?)", (kst(DAY - 1, 19),))
        self.station.store.db.execute("DELETE FROM segments WHERE started_at=?", (kst(DAY - 1, 19),))

    async def test_reading_in_a_presenters_silence_breaks_only_for_a_song(self):
        await self.open(kst(DAY, 0), None)
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        self.reel(ad_clip("Sponsor"))
        await self.signal()
        seg = await self.at(kst(DAY, 0) + 300)
        while self.label(seg) != "unsu intro":
            seg = await self.next()
        self.assertEqual(await self.labels(4), ["unsu chapter 1", "A", "B", "C"])
        self.assertEqual(await self.labels(3), ["song intro", "song", "unsu chapter 2"])


class PlayoutHistoryTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def test_starts_are_ordered_by_playout_not_by_admission_or_the_clock(self):
        store = RadioStore(self.root)
        self.addCleanup(store.close)
        now = kst(DAY, 0)

        def admit(channel: str = "main") -> str:
            return store.enqueue_segment(channel=channel, kind=SPOT, duration=10, speaker="station", title="x",
                                         audio_file="x.mp3", now=now)["id"]

        early, piece, other, last = admit(), admit(), admit("lounge"), admit()
        present(store.start_segment(piece, now))
        store.finish_segment(piece, now=now + 10)
        self.assertEqual(store.aired_after("main", piece), ())
        present(store.start_segment(other, now + 10))
        # Admitted before the piece, aired after it, on a clock set back a minute.
        store.record_station_play(present(store.start_segment(early, now - 60)), "ad", None, None)
        store.finish_segment(early, now=now - 50)
        present(store.start_segment(last, now - 90))
        self.assertEqual(store.aired_after("main", piece), (
            AiredSegment(SPOT, "station", now - 50, "ad", "transition"), AiredSegment(SPOT, "station", now - 80, None, None),
        ))

    def test_the_starts_after_a_piece_are_read_without_the_nights_before_it(self):
        store = RadioStore(self.root)
        self.addCleanup(store.close)
        now = kst(DAY, 0)
        with store.transaction():
            for n in range(2000):
                seg = store.enqueue_segment(channel="main", kind=SPOT, duration=1, speaker="station", title="x",
                                            audio_file="x.mp3", now=now + n)
                present(store.start_segment(seg["id"], now + n))
                store.finish_segment(seg["id"], now=now + n + 1)
        steps = []
        store.db.set_progress_handler(lambda: steps.append(1), 100)
        self.assertEqual(store.aired_after("main", seg["id"]), ())
        store.db.set_progress_handler(None, 0)
        self.assertLess(len(steps), 5)

    def test_an_earlier_database_gains_the_purpose_and_keeps_its_signals_as_transitions(self):
        store = RadioStore(self.root)
        now = kst(DAY, 0)
        seg = store.enqueue_segment(channel="main", kind=SPOT, duration=10, speaker="station", title="x",
                                    audio_file="x.mp3", now=now)
        store.record_station_play(present(store.start_segment(seg["id"], now)), "signal", None, None)
        path = Path(store.db.execute("PRAGMA database_list").fetchone()["file"])
        store.close()
        with sqlite3.connect(path) as db:
            db.execute("ALTER TABLE station_plays DROP COLUMN purpose")
        store = RadioStore(self.root)
        self.addCleanup(store.close)
        self.assertEqual([r["purpose"] for r in store.db.execute("SELECT purpose FROM station_plays")], ["transition"])
        self.assertEqual(store.song_start_times("main", now, now + 1), [now])


if __name__ == "__main__":
    unittest.main()
