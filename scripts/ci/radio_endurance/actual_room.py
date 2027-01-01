"""Recreate the end of a show with a real station queue and deterministic spoken lengths."""
import sys,json,unittest,math
from unittest.mock import patch
from pathlib import Path
sys.path.insert(0,str(Path("addons/tests").resolve()))
from test_radio_timed_notices import TimedNotices,_kst_ts
version,folder=sys.argv[1:]
cases=[
    ("close-22",289.631,214,277,7.58,7.58),
    ("longer-introduction",289.631,214,277,7.58,10.23),
    ("revise-overrun",289.631,214,277,7.58,15.14),
    ("no-voice",289.631,214,277,7.58,0),
    ("intro-decisive",354,214,345,7.58,7.58),
    ("more-room",365,214,345,7.58,7.58),
    ("two-songs",430,158,240,13.74,13.74),
    ("protected",264.784,158,240,13.74,13.74),
    ("host",289.631,214,277,7.58,7.58),
    ("booked",289.631,214,277,7.58,7.58),
    ("editor",289.631,214,277,7.58,7.58),
]
result=[]
class Station(TimedNotices):
    async def runTest(self):
        label,room,short,long,voice,new=self.case
        self.use(timed_minutes=[0,30])
        ids=await self.stock(short,long)
        self.configure(after_seconds=1,min_seconds=135)
        end=_kst_ts(23,59)+86400+60
        if label=="booked":
            end-=1800
            self.campaign(30)
        self.now=end-room-41.48
        synth=self.voice.synthesize
        async def host(*args,**kw):
            filename,_=await synth(*args,**kw)
            return filename,41.48
        with patch.object(self.voice,"synthesize",new=host):
            await self.air.speak(actor="host-a",channel="main",text="오늘은 창문 너머의 소리를 들었어요.",delivery="ad_lib",consent=True)
        await self.air.tick()
        turn=self.store.current_segment()
        self.assertEqual(turn["speaker"],"host-a")
        self.assertAlmostEqual(turn["ends_at"],end-room,places=3)
        if label=="host":
            await self.air.speak(actor="host-a",channel="main",text="바로 옆에서 나던 소리도 있었네요.",delivery="scripted",consent=True)
        attempts=[]
        async def intro(*args,**kw):
            seconds=voice if not attempts else new
            attempts.append(seconds)
            if not seconds:return None,0
            filename,_=await synth(*args,**kw)
            return filename,seconds
        def draw(pool):
            return ids[0] if ids[0] in pool else pool[0]
        with patch("reserve_music.secrets.choice",side_effect=draw),patch.object(self.voice,"synthesize",new=intro),patch.object(self.air.show_songs,"on_now",return_value=tuple(ids)if label=="editor"else ()):
            self.now+=11.40
            await self.prepare()
            self.now+=3
            await self.prepare()
            intro_seg=await self.boundary()
            song=await self.boundary()
            await self.boundary()
        aired=self.store.get_segment(song['id'])
        self.assertEqual((intro_seg["kind"],intro_seg["speaker"]),("voice","station"))
        self.assertEqual((song["kind"],song["speaker"],aired["status"]),("track","station","finished"))
        expected=int(label=="protected" or (version=="change" and label in ("close-22","longer-introduction","intro-decisive")))
        self.assertEqual(song["track_id"],ids[expected])
        self.assertAlmostEqual(aired["duration"],long if expected else short,places=3)
        self.assertAlmostEqual(intro_seg["started_at"],turn["ends_at"],places=3)
        self.assertLessEqual(aired["ends_at"],end)
        self.assertLessEqual(len(attempts),2)
        take=dict(situation=label,room=room,track=song["duration"],intro=intro_seg["duration"],attempts=attempts,
                  left=round(end-aired["ends_at"],4),at=round(intro_seg["started_at"]-turn["ends_at"],5))
        print("Observed "+json.dumps(take),flush=True)
        result.append(take)
        self.assertEqual(len(attempts), 2 if label=="protected"or(version=="change" and label in ("close-22","longer-introduction","revise-overrun","no-voice","intro-decisive")) else 1)
suite=unittest.TestSuite()
for c in cases:
    station=Station("runTest")
    station.case=c
    suite.addTest(station)
s=unittest.TextTestRunner(verbosity=2).run(suite)
Path(folder,version+"-reserve.json").write_text(json.dumps(result))
if not s.wasSuccessful()or s.skipped:raise SystemExit(1)
