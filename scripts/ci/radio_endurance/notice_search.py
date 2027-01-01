"""Measure a local catalog, its signed windows and a policy on a fake broadcast clock."""
import json,math,statistics,sys,time,unittest
from pathlib import Path
sys.path.insert(0,str(Path("addons/tests").resolve()))
import test_radio_show_songs as suite
from models import TrackSource

version,folder=sys.argv[1:]
class Aircheck(suite.ShowSongTests):
 async def runTest(self):
  room=186.072
  booked,_=await self.before_campaign(room)
  # The unit fixture takes its ad out of circulation one minute later.
  # This replay keeps it available for the full station window.
  reel=self.air.breaks
  window=self.config.station.timed_window_seconds
  self.assertEqual(window,480)
  spot=suite.StationClip("Campaign","Spot","spot-1630.mp3",12,None,
        suite.Rotation("ad",minute=30,start=booked,end=booked+window,channels=("main",)))
  self.air.breaks=suite.StationBreaks(self.store.audio_dir,
     [r for r in reel.short+reel.music if r.filename!=spot.filename]+[spot])
  first=self.store.current_segment()
  for i,sec in enumerate((214,226,361,145)):
   self.store.upsert_track(track_id=f"F012345678{i}",source=TrackSource.YOUTUBE,
      artist="가상방송",title=("낮빛"+str(i)) if i!=3 else "저녁빛",seconds=sec)
  def summary(rows):
   return [[r["seconds"],r.get("notice_margin_seconds")] for r in rows]
  async def search(actor='host-a',**kw):
   return await self.call(actor,"radio_search",channel="main",query="낮빛",source="catalog",**kw)
  status=(await self.call("host-a","radio_status",channel="main",discussion=True))["channel"]["next_break"]
  self.assertEqual(status["timed_notice"]["seconds_after_track"],186)
  single=await search()
  self.assertEqual(sorted(r["seconds"] for r in single["tracks"]),[214,226,361])
  times=[]
  for i in range(33):
   t=time.perf_counter_ns()
   found=await search()
   elapsed=(time.perf_counter_ns()-t)/1e6
   if i>=3:times.append(round(elapsed,4))
   self.assertEqual(summary(found["tracks"]),summary(single["tracks"]))
  paired=await search(compare_with="저녁빛")
  pool=paired["tracks"]+paired["comparison"]["tracks"]
  pair=summary(pool)
  self.assertEqual(sorted(k[0] for k in pair),[145,214,226,361])
  for k,v in pair+summary(single["tracks"]):
   self.assertEqual(v,186-k if version=="change" else None)
  actual=single.get("timed_notice")
  self.assertEqual(actual,status["timed_notice"] if version=="change" else None)
  outsider=await search("host-b",compare_with="저녁빛")
  self.assertNotIn("timed_notice",outsider)
  self.assertTrue(all("notice_margin_seconds" not in i for i in outsider["tracks"]+outsider["comparison"]["tracks"]))
  self.assertEqual(first["id"],self.store.current_segment()["id"])
  self.assertFalse(self.store.next_queued("main"))
  extra={"version":version,"case":self.variant,"one":summary(single["tracks"]),"pair":pair,"available":actual,
         "host_b":outsider.get("timed_notice"),"elapsed_ms":times,"median_ms":round(statistics.median(times),4),
         "p95_ms":sorted(times)[math.ceil(len(times)*.95)-1]}
  if self.variant=="request":
   self.store.add_listener_request(channel="main",listener_name="L",query_text="신청",now=self.now)
   waiting=await search()
   self.assertNotIn("timed_notice",waiting)
   self.assertTrue(all("notice_margin_seconds" not in r for r in waiting["tracks"]))
   self.assertEqual(self.store.count_pending_requests("main"),1)
   self.assertFalse(self.store.next_queued("main"))
   extra.update(pending=1,waiting=summary(waiting["tracks"]))
  else:
   # Same artificial decision rule on both commits. The alternative is fictional.
   default=next(r for r in pool if r["seconds"]==226)
   pick=next((r for r in pool if (r.get("notice_margin_seconds") or 0)>=35),default)
   synth=self.voice.synthesize
   async def speak(*a,**k):
    name,seconds=await synth(*a,**k)
    return name,34.5 if name else seconds
   self.voice.synthesize=speak
   draft=await self.air.speak(actor="host-a",channel="main",text="한낮의 창가에서 만난 빛깔입니다. {song}.",
                         consent=True,delivery="scripted",track_id=pick["id"])
   event,=self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                (draft["script_id"],)).fetchone()
   await self.air.scripts.review("editor",draft["script_id"],1,suite.Verdict.APPROVE,None,None,event,None)
   await self.air.tick()
   intro=await self.boundary()
   song=await self.boundary()
   self.assertEqual((intro["duration"],song["track_id"],song["duration"]),(34.5,pick["id"],pick["seconds"]))
   self.now=song["ends_at"]
   remaining=max(0,booked-self.now)
   await self.air.tick()
   if remaining:
    self.assertIsNone(self.store.current_segment())
    self.now=booked
    await self.air.tick()
   ad=self.store.current_segment()
   self.assertIsNotNone(ad)
   self.assertEqual(ad['audio_file'],"spot-1630.mp3")
   rows=[[s["speaker"],round(s["started_at"]-booked,3),s["duration"]] for s in (intro,song,ad)]
   extra.update(rows=rows,wait_s=round(remaining,3),delay_s=round(ad["started_at"]-booked,3))
   self.assertEqual(extra["delay_s"],0 if version=="change" else 74.428)
  Path(folder,version+'-'+self.variant+'.json').write_text(json.dumps(extra))
  print("Observed "+json.dumps({k:v for k,v in extra.items() if k!="elapsed_ms"}),flush=True)
cases=unittest.TestSuite()
for item in ("compare","request"):
 instance=Aircheck("runTest")
 instance.variant=item
 cases.addTest(instance)
result=unittest.TextTestRunner(verbosity=2).run(cases)
if not result.wasSuccessful() or result.skipped:raise SystemExit(1)
