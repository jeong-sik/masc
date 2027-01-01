"""Measure the whole presenter song while the preceding station filler is still replaceable."""
import json
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path("addons/tests").resolve()))
import test_radio_timed_notices as notices
from radio_fixture import _kst_ts
from script_desk import Verdict

version, folder = sys.argv[1:]

class Handover(notices.TimedNotices):
    async def review(self, draft):
        event, = self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                      (draft["script_id"],)).fetchone()
        await self.air.scripts.review("editor", draft["script_id"], 1, Verdict.APPROVE, None, None, event, None)

    async def advance(self):
        self.now = self.store.current_segment()["ends_at"] + 0.001
        await self.air.tick()
        return self.store.current_segment()

    async def runTest(self):
        self.use(timed_minutes=[0,30])
        lead=self.case=="lead"
        close=self.case=="intro"
        station_length=6.0 if lead else 12.94
        host_length=6.0 if close or lead else 46.02
        pool=(146,240,180,202,238) if close else (146,256,180 if lead else 136,202)
        own, long, short, prev, *_ = await self.stock(*pool)
        self.configure(min_seconds=135,after_seconds=1)
        end = _kst_ts(23,59) + 86400 + 60
        cut = end - (425 if lead else 400 if close else 450.339)
        self.now = cut - 6.002 - 202
        prev_script = await self.air.speak(actor="host-a",channel="main",text="앞 곡의 소개입니다. {song}.",
                                           consent=True,delivery="scripted",track_id=prev)
        await self.review(prev_script)
        await self.air.tick()
        previous = await self.advance()
        self.assertEqual(previous["track_id"], prev)
        self.assertAlmostEqual(previous["ends_at"]+.001,cut,places=4)

        choose = patch("reserve_music.secrets.choice",side_effect=lambda ids:long if long in ids else ids[0])
        choose.start()
        self.addCleanup(choose.stop)
        synth = self.voice.synthesize
        async def station(*args,**kwargs):
            if self.case == "failure" and self.now >= cut-10:
                return None,0
            name,duration = await synth(*args,**kwargs)
            return name,station_length if name else duration
        self.voice.synthesize=station
        if self.case in ("ready", "failure"):
            self.now += 15
            await self.prepare()
            self.assertEqual(self.air.reserve.prepared["main"].recording.track_id,long)
        self.now = cut - 92.051
        introduction = ("오늘 이 자리의 마지막 이야기를 이어 갑니다. " * 15)[:275] + "마지막 곡입니다. {song}."
        if close or lead: introduction = "이제 마지막 곡입니다. {song}."
        if lead:
            first = await self.air.speak(actor="host-a",channel="main",text="앞에 기다리던 소식부터 전해드릴게요. " * 7,
                                         consent=True,delivery="scripted")
        draft = await self.air.speak(actor="host-a",channel="main",text=introduction,
                                     consent=True,delivery="scripted",track_id=own)
        n, = self.store.db.execute("SELECT length(json_extract(copy_json,'$.text')) FROM radio_script_versions WHERE script_id=?",
                                   (draft["script_id"],)).fetchone()
        self.now = cut - 5
        await self.prepare()
        self.now = cut
        await self.air.tick()
        reserve_intro = self.store.current_segment()
        self.assertEqual(reserve_intro["speaker"],"station")
        fill = await self.advance()
        self.assertEqual(fill["track_id"], short if version=="change" and self.case!="failure" else long)
        async def host(*args,**kwargs):
            name,duration = await synth(*args,**kwargs)
            return name,(24 if lead and self.read_first else host_length) if name else duration
        self.voice.synthesize = host
        self.now = cut+15.487
        if lead:
            self.read_first=True
            await self.review(first)
            self.read_first=False
        await self.review(draft)
        if lead:
            spoken=await self.advance()
            self.assertAlmostEqual(spoken["duration"],24)
        intro = await self.advance()
        self.assertEqual(intro["speaker"],"host-a")
        pick = await self.advance()
        self.assertEqual(pick["track_id"],own)
        self.now = pick["ends_at"]
        await self.air.tick()
        done = self.store.get_segment(pick["id"])
        played = round(done["ends_at"]-done["started_at"],3)
        result = dict(case=self.case,version=version,characters=n,previous=previous["duration"],
                      at_cut=round(end-reserve_intro["started_at"],3),station_intro=reserve_intro["duration"],
                      approval=15.487,earlier=24 if lead else 0,station=fill["duration"],presenter=intro["duration"],song=pick["duration"],
                      played=played,lost=round(146-played,3),left=round(end-done["ends_at"],3),status=done["status"])
        print("Observed "+json.dumps(result),flush=True)
        Path(folder,version+"-"+self.case+".json").write_text(json.dumps(result))
        if version=="change" and self.case!="failure":
            self.assertEqual(result["lost"],0)
        elif self.case in ("cold","ready","failure"):
            self.assertEqual(result["lost"],10.624)
        else:
            self.assertGreater(result["lost"],0)

suite = unittest.TestSuite()
for case in ("cold","ready","failure","lead","intro"):
    test = Handover("runTest")
    test.case = case
    suite.addTest(test)
result=unittest.TextTestRunner(verbosity=2).run(suite)
if not result.wasSuccessful() or result.skipped:
    raise SystemExit(1)
