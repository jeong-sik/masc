"""The first words of a programme, approved and recorded while the one before it is on air."""

import asyncio

from radio_fixture import _kst_ts
from radio_script_desk_case import EDITOR, NOTE, STATION, ScriptDeskCase
from models import TrackSource

ALL_DAY = '''  start_hour = 0
  end_hour = 24
  title = "All-Day Main"
  host = "host-a"
  concept = "Eclectic music"
  panelists = ["host-b", "guest-c"]
'''
EVENING = '''  start_hour = 16
  end_hour = 18
  title = "Late Afternoon"
  host = "host-a"

  [[channels.shows]]
  start_hour = 18
  end_hour = 20
  title = "Way Home"
  host = "host-a"
  panelists = ["guest-c"]

  [[channels.shows]]
  start_hour = 20
  end_hour = 22
  title = "Night Tales"
  host = "host-b"
'''
OPENING = "퇴근길입니다. 오늘은 돌아가는 길에 듣던 노래를 물어볼게요. 하늘의 먼 바다."
HOUR = 3600


class ProgrammeOpening(ScriptDeskCase):
    async def asyncSetUp(self):
        await super().asyncSetUp()
        self.set_station(EVENING)
        self.start = _kst_ts(18, 0)
        self.now = self.start - 600
        await self.air.tick()

    def set_station(self, shows):
        self.assertIn(ALL_DAY, STATION)
        self.cfg.write_text(STATION.replace(ALL_DAY, shows).replace("[station]", "[station]\none_song_ahead = true", 1))
        self.cfg_live.reload_strict()

    async def open_next(self, who="host-a", **changes):
        args = {"text": OPENING, "consent": True, "channel": "main", "track_id": self.track["id"], **changes}
        return await self.call(who, "radio_speak", opens_next_show=True, **args)

    async def tick(self):
        await self.air.tick()
        await asyncio.gather(*self.air.scripts.recordings.values())

    async def approved(self):
        item = await self.open_next()
        ref = {"script_id": item["script_id"], "revision": item["revision"]}
        await self.review(EDITOR, **ref, decision="approve")
        return ref

    async def opening(self, who="host-a"):
        return (await self.call(who, "radio_status", channel="main"))["channel"]["next_show"]["opening"]

    def recorded(self):
        return [words for speaker, words in self.voice.calls if speaker == "host-a"]

    def host_queue(self):
        return [line["text"] for line in self.store.queued_segments("main") if line["speaker"] == "host-a"]

    async def on_air_at_the_start(self):
        """Cross the hour as the station clock does and return what it plays."""
        self.now = self.start
        await self.tick()
        await self.air.tick()
        return self.store.current_segment("main")

    async def test_an_approved_opening_is_recorded_early_and_airs_when_its_programme_starts(self):
        self.assertIsNone(await self.opening())
        await self.approved()
        self.assertTrue((await self.opening())["awaiting_recording"])
        await self.tick()
        self.assertTrue((await self.opening())["recorded"])
        self.assertEqual(self.recorded(), [OPENING])
        self.assertNotIn(OPENING, self.host_queue())

        line = await self.on_air_at_the_start()
        self.assertEqual((line["speaker"], line["text"]), ("host-a", OPENING))
        self.assertEqual(self.recorded(), [OPENING])  # The words were not recorded again.
        self.now = line["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["track_id"], self.track["id"])

    async def test_an_opening_leaves_the_presenter_on_air_their_own_turn(self):
        before = (await self.call("host-a", "radio_status", channel="main"))["channel"]["next_break"]
        await self.approved()
        status = await self.call("host-a", "radio_status", channel="main")
        self.assertIsNone(status["my_active_shift"]["pending_script"])
        self.assertEqual(status["channel"]["next_break"], before)

        other = self.store.upsert_track(track_id="KJIHGFEDCBA", source=TrackSource.YOUTUBE,
                                        artist="구름", title="아침", seconds=125)["id"]
        await self.call("host-a", "radio_speak", rejected=True, **self.speech)  # The opening reserved this song.
        ref = await self.draft(track_id=other)
        done = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(done["state"], "queued")
        await self.tick()
        self.assertTrue((await self.opening())["recorded"])

    async def test_a_rewritten_opening_airs_in_its_new_words(self):
        item = await self.open_next()
        ref = {"script_id": item["script_id"], "revision": item["revision"]}
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        words = "퇴근길, 문이 열릴 때마다 노래가 조금씩 새어 나오죠. 하늘의 먼 바다."
        again = await self.call("host-a", "radio_script_revise", **ref, text=words, consent=True)
        await self.review(EDITOR, script_id=ref["script_id"], revision=again["revision"], decision="approve")
        await self.tick()
        self.assertEqual((await self.on_air_at_the_start())["text"], words)

    async def test_an_opening_still_in_review_becomes_a_script_of_the_programme(self):
        item = await self.open_next()
        ref = {"script_id": item["script_id"], "revision": item["revision"]}
        grant = self.event(ref)
        self.assertNotIn(OPENING, str(await self.on_air_at_the_start()))
        pending = (await self.call("host-a", "radio_status", channel="main"))["my_active_shift"]["pending_script"]
        self.assertEqual(pending["script_id"], ref["script_id"])
        done = await self.call(EDITOR, "radio_script_review", **ref, decision="approve", grant=grant)
        self.assertEqual(done["state"], "queued")

    async def test_a_recorded_opening_ends_with_the_programme_it_was_written_for(self):
        ref = await self.approved()
        await self.tick()
        self.set_station(EVENING.replace("Way Home", "Late Traffic"))
        await self.tick()
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "programme_changed"))
        self.assertIsNone(await self.opening())
        self.assertNotEqual((await self.on_air_at_the_start() or {}).get("text"), OPENING)

    async def test_an_approved_opening_survives_a_restart(self):
        await self.approved()
        await self.tick()
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        await self.tick()
        self.assertTrue((await self.opening())["recorded"])
        self.assertEqual((await self.on_air_at_the_start())["text"], OPENING)

    async def test_only_the_next_presenter_opens_and_once(self):
        await self.open_next("host-b", rejected=True)
        await self.open_next(ask_guest="guest-c", rejected=True)
        first = await self.open_next()
        self.assertEqual((await self.open_next())["script_id"], first["script_id"])
        await self.open_next(text="다른 말로 문을 열어 볼게요. 하늘의 먼 바다.", rejected=True)

        self.now = self.start + HOUR
        await self.tick()
        await self.open_next(rejected=True)
        words = {"text": "밤이 깊었네요. 오늘 밤 이야기를 시작합니다.", "consent": True, "channel": "main"}
        last = await self.call("host-b", "radio_speak", opens_next_show=True, **words)
        self.assertEqual(last["opens_at"], self.start + 2 * HOUR)
