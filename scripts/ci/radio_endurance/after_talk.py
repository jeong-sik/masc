"""Drive only the presenter and desk APIs on the two revisions with the same fake clock."""
import json,sys,unittest
from pathlib import Path
sys.path.insert(0,str(Path("addons/tests").resolve()))
import radio_script_desk_case as desk
from station_breaks import StationClip,StationBreaks,Rotation
from radio_fixture import _kst_ts
from models import TrackSource

version,folder=sys.argv[1:]
class Aircheck(desk.ScriptDeskCase):
 async def runTest(self):
  at=_kst_ts(14,30)
  delta=196.79157 if self.test_case!='short' else 84
  self.now=at-delta-241-6
  def after(v):return round(v-at,5)
  ad=StationClip("Campaign","Spot","spot-1430.mp3",15.378,None,
           Rotation("ad",minute=30,start=at,end=at+480,channels=("main",)))
  (self.store.audio_dir/ad.filename).write_bytes(b'ID3'+bytes(512))
  self.cfg.write_text(desk.STATION.replace("[station]","[station]\ntimed_minutes = [0, 30]\nreview_prepared_replies = true\none_song_ahead = true"))
  self.cfg_live.reload_strict()
  other=StationClip("Cinema","Intro","cinema-theme.mp3",37,6,Rotation("original", channels=("cinema",)), "a"*64)
  (self.store.audio_dir/other.filename).write_bytes(b'ID3'+bytes(512))
  self.air.breaks=StationBreaks(self.store.audio_dir,[ad,other])
  self.air.prepare_panel=True
  self.air.wired_outputs.add("mic-host-a")
  track=self.store.upsert_track(track_id="TUVWXYZabcd",source=TrackSource.YOUTUBE,artist="테스트",title="빈 자리",seconds=241)
  durations=iter((6.0,32.78,35.34,22.8,34.12))
  synth=self.voice.synthesize
  async def speak(*a,**k):
   name,seconds=await synth(*a,**k)
   return name,next(durations) if name else seconds
  self.voice.synthesize=speak
  first=await self.draft(track_id=track["id"],text="함께 들을 노래예요. {song}.")
  await self.review(desk.EDITOR,**first,decision="approve",feedback="곡을 소개합니다.")
  await self.air.tick()
  song=await self.next_daily_item()
  self.assertEqual((song['track_id'],round(song["ends_at"]-at,5)),(track['id'],-delta))
  intro=await self.draft(track_id=None,text="창가에는 빈자리가 있어도 오래 서 있게 돼요.",ask_guest="guest-c")
  await self.review(desk.EDITOR,decision='approve',feedback='자기 생각에서 멈춥니다.',**intro)
  invitation,=(await self.call("guest-c","radio_inbox"))["questions"]
  answer=await self.answer_draft(invitation,text="앉았다가 내려야 할 정류장을 지나친 적이 있거든요.")
  await self.review(desk.EDITOR,decision='approve',feedback='정류장을 떠올립니다.',**answer)
  tail=await self.draft(track_id=None,text="저는 자리를 지키는 값으로 내릴 곳을 잊었네요.",thread_id=invitation['thread_id'],no_reply=True)
  self.now+=95.0
  await self.review(desk.EDITOR,decision='approve',feedback='상대의 말을 받아 생각이 달라졌습니다.',**tail)
  if self.test_case=='request':
   self.store.add_listener_request(channel='main',listener_name='R',query_text='신청',now=self.now)
  if self.test_case=='withdraw':
   await self.call("guest-c","radio_panel_withdraw",ask_id=invitation["ask_id"])
  async def read():
   now=await self.call('host-a','radio_status',channel='main',discussion=True)
   return now["channel"]["next_break"]
  before=await read()
  hint=before.get("after_discussion")
  booked=bool(hint and hint["seconds_before_notice"]>=35)
  accepted=None
  if booked:
   self.now+=26.0
   extra=await self.draft(track_id=None,text="차가 멈춰 선 사이에는 그제야 길 건너도 눈에 들어와요.")
   self.assertNotIn('after_discussion',await read())
   self.now+=63.0
   await self.review(desk.EDITOR,decision='approve',feedback='다음 장면을 엽니다.',**extra)
   accepted=after(self.now)
   self.assertNotIn('after_discussion',await read())
  rows=[]
  waiting=None
  if self.test_case in ('time','short'):
   for _ in range(3+int(booked)):
    u=await self.next_daily_item()
    self.assertIsNotNone(u)
    rows.append([u['speaker'],after(u['started_at']),u['duration']])
   self.now=self.store.current_segment()['ends_at']
   waiting=max(0,round(at-self.now,5))
   await self.air.tick()
   if self.now<at:
    self.assertIsNone(self.store.current_segment())
    self.now=at
    await self.air.tick()
   cue=self.store.current_segment()
   self.assertEqual(cue['audio_file'],ad.filename)
   rows.append([cue['speaker'],after(cue['started_at']),cue['duration']])
  data=dict(version=version,case=self.test_case,wait_to_notice=waiting,
       seconds=hint["seconds_before_notice"]if hint else None,more=booked,rows=rows,
       accepted=accepted,requests=self.store.count_pending_requests("main"))
  Path(folder,version+'-'+self.test_case+'.json').write_text(json.dumps(data))
  print("Observed "+json.dumps(data),flush=True)
  expected={"time":105,"short":0}.get(self.test_case) if version=='change'else None
  self.assertEqual(data["seconds"],expected)
  self.assertEqual(data["requests"],int(self.test_case=='request'))
  if rows:self.assertEqual([c[0] for c in rows[:3]],['host-a','guest-c','host-a'])
  if self.test_case=='time':self.assertEqual(rows[-1][1],0)
cases=unittest.TestSuite()
for name in ('time','short','request','withdraw'):
 case=Aircheck("runTest")
 case.test_case=name
 cases.addTest(case)
result=unittest.TextTestRunner(verbosity=2).run(cases)
if not result.wasSuccessful() or result.skipped:raise SystemExit(1)
