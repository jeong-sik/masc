"""Compare the actual length left on the station clock for two presenter choices."""
import json
import sys
import unittest
from pathlib import Path
sys.path.insert(0,str(Path("addons/tests").resolve()))
import test_radio_show_songs as shows
from radio_fixture import _kst_ts
from models import TrackSource
from script_desk import Verdict

version, folder = sys.argv[1:]


class LastRecord(shows.ShowSongTests):
    async def runTest(self):
        end = _kst_ts(23,59) + 60
        room = 181.397
        take = 46.02
        self.now = end - room - self.train["seconds"] - 6
        a = self.store.upsert_track(track_id="EFGHIJKLMNO", source=TrackSource.YOUTUBE,
                                    artist="노을", title="물결", seconds=146)
        b = self.store.upsert_track(track_id="FGHIJKLMNOP", source=TrackSource.YOUTUBE,
                                    artist="노을", title="빈터", seconds=120)
        await self.air.speak(actor="host-a", channel="main", text="저녁 막차입니다. {song}.",
                             track_id=self.train["id"], consent=True)
        current = await self.boundary()
        self.assertEqual(current["ends_at"], end - room)
        self.now += 12
        page = await self.call("host-a","radio_search",channel="main",source="catalog",
                               query="물결",compare_with="빈터")
        pair = [page["tracks"][0],page["comparison"]["tracks"][0]]
        self.assertEqual([item["id"] for item in pair],[a["id"],b["id"]])
        margins = [item.get("handover_margin_seconds") for item in pair]
        # On the second trial the presenter follows the returned margin if available.
        choice = int(self.use_margin and margins[0] is not None and margins[0] < take <= margins[1])
        synth = self.voice.synthesize
        async def measured(*args, **kwargs):
            file, duration = await synth(*args, **kwargs)
            return file, take if file else duration
        self.voice.synthesize = measured
        ref = await self.air.speak(actor="host-a",channel="main",text="오후의 마지막 곡입니다. {song}.",
                                   consent=True,delivery="scripted",track_id=pair[choice]["id"])
        event, = self.store.db.execute("select review_event_id from radio_script_versions where script_id=?",
                                         (ref["script_id"],)).fetchone()
        await self.air.scripts.review("editor",ref["script_id"],1,Verdict.APPROVE,None,None,event,None)
        self.now = current["ends_at"]
        await self.air.tick()
        voice = self.store.current_segment()
        self.assertAlmostEqual(voice["duration"],take)
        self.now = voice["ends_at"] + .001
        await self.air.tick()
        aired = self.store.current_segment()
        self.assertEqual(aired["track_id"],pair[choice]["id"])
        self.now = aired["ends_at"]
        await self.air.tick()
        done = self.store.get_segment(aired["id"])
        played = round(done["ends_at"]-done["started_at"],3)
        data = dict(version=version,case="follow" if self.use_margin else "keep", margins=margins,
                    intro=take, seconds=pair[choice]["seconds"],played=played,
                    over=round(pair[choice]["seconds"]-played,3), remaining=round(end-done["ends_at"],3))
        print("Observed "+json.dumps(data),flush=True)
        Path(folder,version+"-"+data["case"]+".json").write_text(json.dumps(data))
        self.assertEqual(margins,[35,61] if version=="change" else [None,None])
        self.assertEqual(data["over"],0 if version=="change" and self.use_margin else 10.624)

suite = unittest.TestSuite()
for use in (False, True):
    test = LastRecord("runTest")
    test.use_margin = use
    suite.addTest(test)
result = unittest.TextTestRunner(verbosity=2).run(suite)
if not result.wasSuccessful() or result.skipped:
    raise SystemExit(1)
