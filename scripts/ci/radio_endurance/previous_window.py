"""Replay prior-slot elapsed times and counts with local fixture recordings only."""
import sys,unittest,json
from pathlib import Path
sys.path.insert(0,str(Path("addons/tests").resolve()))
from radio_broadcast_case import BroadcastCase
from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
from models import SegmentKind, SignalKind
version,folder=sys.argv[1:]
windows=[(8264.285714,8,0,2),(15464.285714,7,2,2),(7391.402513,12,26,26),(7817.214269,12,28,28)]
rows=[]
class Entry(BroadcastCase):
    def emit(self,at,kind,who,title,music=False):
        clip=self.store.enqueue_segment(channel="main",kind=kind,speaker=who,title=title,text=title,
                                        duration=2,audio_file="fake.mp3",now=at)
        self.assertIsNotNone(self.store.start_segment(clip["id"],at))
        if music:self.store.record_interlude(clip["id"],at+1)
        self.store.finish_segment(clip["id"],now=at+2)
    async def runTest(self):
        age,spots,tracks,lines,scenario=self.case
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace("  start_hour = 0", """  start_hour = 0
  end_hour = 22
  host = "host-a"
  title = "Day"

  [[channels.shows]]
  start_hour = 22"""))
        self.config.reload_strict()
        self.now=_kst_ts(23,59)+60
        begin=self.now-7200
        self.emit(self.now-age-20,SegmentKind.TRACK,"host-b","old music")
        self.emit(self.now-age-10,SegmentKind.SPOT,"station","old excerpt",True)
        self.emit(self.now-age,SegmentKind.VOICE,"host-b","old words")
        if scenario=="start":self.emit(begin,SegmentKind.VOICE,"host-a","first")
        if scenario=="excerpt":self.emit(begin,SegmentKind.SPOT,"station","current excerpt",True)
        for i in range(spots):self.emit(begin+10+i*3,SegmentKind.SPOT,"station","id")
        for i in range(tracks):self.emit(begin+100+i*3,SegmentKind.TRACK,"station",str(i))
        for i in range(lines):self.emit(begin+400+i*3,SegmentKind.VOICE,"station","id")
        await self.air.tick()
        start,=(s for s in self.store.due_signals(self.now)if s["kind"]==SignalKind.SHIFT_START and s["binding"]=="mic-host-a")
        shown=json.loads(start["payload_json"])["previous_show_handover"]
        view=await self._call_keeper("host-a","radio_status",{"channel":"main"})
        live=view["structuredContent"]["channel"]["active_shift"]["previous_show_handover"]
        self.assertEqual(live,dict(shown,panel_recap=None)if shown else None)
        x=shown or {}
        old=x.get("closing_words")=="old words"
        old_song=x.get("last_track")in ("old excerpt","old music")
        if scenario=="start":
            self.assertEqual(x.get("closing_words"),"first")
        elif version=="parent":
            self.assertTrue(old)
        else:
            self.assertIsNone(x.get("previous_host"))
            self.assertIsNone(x.get("closing_words"))
        if scenario=="excerpt":
            self.assertEqual(x.get("last_track"),"current excerpt")
        elif tracks:
            self.assertEqual(x.get("last_track"),str(tracks-1))
        elif version=="parent":
            self.assertTrue(old_song)
        elif scenario=="start":
            self.assertIsNone(x.get("last_track"))
        else:self.assertIsNone(shown)
        report=dict(age=age,scenario=scenario,spots=spots,tracks=tracks,station_voice=lines,
                    none=shown is None,earlier_voice=old,earlier_music=old_song,
                    matched_status=True,kept_song=bool(x.get("last_track"))and not old_song)
        print("MEASURE",json.dumps(report),flush=True)
        rows.append(report)
suite=unittest.TestSuite()
for case in [(*r,"station")for r in windows]+[(8000,1,0,0,"start"),(8000,1,0,0,"excerpt")]:
    t=Entry("runTest");t.case=case;suite.addTest(t)
res=unittest.TextTestRunner(verbosity=2).run(suite)
Path(folder,version+"-windows.json").write_text(json.dumps(rows))
if res.skipped or not res.wasSuccessful():raise SystemExit(1)
