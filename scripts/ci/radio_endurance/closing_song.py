"""Replay an introduction overlapping the closing bell without programme text or provider media."""
import json
import sys
import unittest
from pathlib import Path
sys.path.insert(0, str(Path("addons/tests").resolve()))
from test_radio_show_songs import desk, reserve, TrackSource
version, directory = sys.argv[1:]
results = []

class Trial(desk.ScriptDeskCase):
    async def overlap(self, delay, read_late=False):
        self.next_song_policy()
        self.track = self.store.upsert_track(
            track_id=self.track["id"], source=TrackSource.YOUTUBE, artist="하늘", title="가상의 곡", seconds=140)
        end = reserve._kst_ts(23, 59) + 60
        self.now = end - 259.807
        original = self.voice.synthesize
        async def voice(*args, **kwargs):
            name, seconds = await original(*args, **kwargs)
            return name, 33.46 if len(self.voice.calls) == 1 else seconds
        self.voice.synthesize = voice
        ref = await self.draft(text="봉투가 반쯤 열린 편지예요. {song}.")
        await self.review(desk.EDITOR, **ref, decision="approve")
        await self.air.tick()
        intro = self.store.current_segment()
        self.assertEqual(intro["kind"],"voice")
        self.assertAlmostEqual(intro["duration"], 33.46, places=5)
        self.now = end - 233.423
        await self.air.tick()
        planned = await self.story_break(discussion=True)
        self.assertEqual(planned["state"],"handover")
        self.assertTrue(planned["song_reserved"])
        self.assertNotIn("programme_end",planned)
        self.assertEqual([x["track_id"] for x in self.store.queued_segments()], [self.track["id"]])
        msg = planned.get("after_introduction")
        if version == "change":
            self.assertEqual(msg,dict(ends_at=end,seconds_after_track=86))
        else:
            self.assertIsNone(msg)
        for actor in [None,"guest-c","host-b"]:
            self.assertNotIn("after_introduction", await self.story_break(actor,discussion=True))
        denied=await self.call(desk.EDITOR,"radio_status",channel="main",discussion=True,rejected=True)
        self.assertEqual(denied["code"],"unauthorized_participant")
        row = dict(clock_before=round(end-self.now,4), voice_left=round(intro["ends_at"]-self.now,5),
                   reserved=planned["song_reserved"], delay=delay, planned=msg, late_cut=read_late)
        results.append(row)
        self.now = intro["ends_at"] + delay
        await self.air.tick()
        track = self.store.current_segment()
        self.assertEqual(track["track_id"],self.track["id"])
        seen = await self.story_break(discussion=True)
        self.assertNotIn("after_introduction",seen)
        left = end - track["ends_at"]
        self.assertEqual(seen["programme_end"]["seconds_after_track"],int(left))
        self.assertLess(abs(left + delay - 86.347),.00001)
        row.update(actual_seconds=round(left,5),current=seen["programme_end"])
        ref = await self.draft(text="들춰 보니 보낸 사람의 이름이 제 이름이에요.",track_id=None)
        queued = await self.review(desk.EDITOR,**ref,decision="approve")
        self.now = end-5 if read_late else track["ends_at"]
        await self.air.tick()
        line = self.store.get_segment(queued["voice_segment_id"])
        if read_late:
            self.assertIsNone(line["started_at"])
            reason = (await self.call("host-a","radio_scripts",script_id=ref["script_id"]))["cancellation_reason"]
            self.assertEqual(reason,"no_airtime")
            row.update(last_started=False, refusal=reason)
        else:
            self.assertEqual(line["started_at"],track["ends_at"])
            self.assertLess(line["ends_at"],end)
            await self.next_daily_item()
            self.assertEqual(self.store.get_segment(line["id"])["status"],"finished")
            row.update(last_started=True,last_seconds=line["duration"],remaining=round(end-line["ends_at"],4))
        print("Observed",version,json.dumps(row),flush=True)

    async def test_actual_offset(self):
        await self.overlap(.00072)
    async def test_budget_spent(self):
        await self.overlap(.602)
    async def test_late_tick(self):
        await self.overlap(.3,True)

result=unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.loadTestsFromTestCase(Trial))
Path(directory, version+"-cut.json").write_text(json.dumps(results,indent=1))
if not result.wasSuccessful() or result.skipped:raise SystemExit(1)
