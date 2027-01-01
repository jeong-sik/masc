"""Two catalogue services, one direct start count, and a correction. No provider calls."""
from pathlib import Path
import json,sys,unittest,zipfile
sys.path.insert(0,str(Path('addons/tests').resolve()))
import test_radio_daily_studio as ds
rev,output=sys.argv[1:]
root=Path(output)
class Run(ds.DailyTests):
 async def runTest(self):
  self.enable()
  def apple(code="GB-ABC-07-00020"):
   return self.store.upsert_track(track_id="apple:1550001234",source=ds.TrackSource.APPLE_MUSIC,artist="수평선",title="같이 걷던 길",seconds=204,isrc=code)["id"]
  selected=apple()
  was=self.store.upsert_track(track_id="spotify:track:"+"x"*22,source=ds.TrackSource.SPOTIFY,artist="수평선과 노을",title="같이 걷던 길 (노을 참여)",seconds=204,isrc="GBABC0700020")["id"]
  unrelated=self.recording("ABCDEFGHIJK","수평선")
  choice=(selected,"오후 두 번째 후보, 같은 녹음을 다른 서비스에서 찾아보기")
  await self.choose((unrelated,"다른 노래입니다."),choice)
  results=[]
  async def inspect(step):
   await self.refresh()
   key=rev+"-"+step
   (root/(key+".html")).write_bytes((self.output/"index.html").read_bytes())
   with zipfile.ZipFile(self.output/(self.day+".zip")) as f:
    present="choice-references.csv"in f.namelist()
   matches=self.csv('choice-references')[1:] if present else []
   counts=self.csv('choices')[2][10:]
   result=dict(version=rev,step=step,exact=counts[0],first=counts[1],references=matches)
   print("Observed "+json.dumps(result,ensure_ascii=False),flush=True)
   results.append(result)
   self.assertEqual(len(matches),int(rev=="change" and step in ("other","both")))
  self.clock.advance(1)
  self.finish(self.start(kind=ds.SegmentKind.TRACK,track_id=was,seconds=204),seconds=204)
  await inspect("other")
  self.finish(self.start(kind=ds.SegmentKind.TRACK,track_id=selected,seconds=204),seconds=204)
  await inspect("both")
  apple("GBABC0700021")
  await inspect("corrected")
  self.assertEqual([r["exact"] for r in results],["0","1","1"])
  (root/(rev+".json")).write_text(json.dumps(results,ensure_ascii=False,indent=2))
  apple()
  def third(code):
   return self.store.upsert_track(track_id="https://soundcloud.com/demo-channel/track-for-desk",source=ds.TrackSource.SOUNDCLOUD,artist="수평선",title="같이 걷던 길",seconds=204,isrc=code)["id"]
  played=third("GBABC0700020")
  await self.choose((selected,"선곡 재확인"))
  self.clock.advance(2)
  self.finish(self.start(kind=ds.SegmentKind.TRACK,track_id=played,seconds=204),seconds=204)
  day=await self.refresh()
  self.clock.advance(day.end-self.clock()+2)
  counts=[]
  for step,code in [("closed","GBABC0700020"),("revised","GBABC0700021"),("restored","GBABC0700020")]:
   self.assertEqual(played,third(code))
   await self.refresh()
   with zipfile.ZipFile(self.output/(self.day+".zip")) as f: present="choice-references.csv"in f.namelist()
   refs=self.csv("choice-references")[1:] if present else []
   exact=self.csv("choices")[1][10:]
   page=(self.output/(self.day+'.html')).read_bytes()
   (root/(rev+"-"+step+".html")).write_bytes(page)
   counts.append(dict(step=step,code=code,links=len(refs),exact=exact))
   self.assertEqual(exact,["0",""])
   if refs:self.assertEqual(refs[0][7:9],["SoundCloud",played])
  print("Revised "+json.dumps(counts),flush=True)
  self.assertEqual([r["links"]for r in counts],[1,0,1] if rev=="change"else [0,0,0])
  (root/(rev+"-closure.json")).write_text(json.dumps(counts,indent=1))
result=unittest.TextTestRunner(verbosity=2).run(Run("runTest"))
if not result.wasSuccessful()or result.skipped:raise SystemExit(1)
