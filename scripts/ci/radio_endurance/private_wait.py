import asyncio,sys,unittest,hashlib,tempfile,os,math,json
from pathlib import Path
from dataclasses import replace
sys.path.insert(0,str(Path("addons/tests").resolve()))
import test_radio_timed_notices as timetable
from search import TrackSearcher
from worker import RadioWorker
version,name=sys.argv[1:]
from radio_fixture import _kst_ts
from station_breaks import Rotation,StationBreaks, StationClip
from script_desk import Verdict
from models import SegmentKind

class SignalWait(timetable.TimedNotices):
    async def runTest(self):
        from pathlib import Path
        self.use(timed_minutes=[0,30],panel_buffer_seconds=180, panel_start_seconds=60,
                 panel_idle_seconds=360,panel_followup_seconds=360,panel_review_seconds=900,
                 panel_ask_timeout_seconds=300,buffer_panel_after_song='true',
                 review_prepared_replies='true',
                 song_cooldown_hours=30)
        config=self.home/'station.toml'
        config.write_text(config.read_text().replace('idle_spot_delay_seconds = 10','idle_spot_delay_seconds = 15'))
        self.config.reload_strict()
        self.air.prepare_panel=True
        self.configure(before_panel=True,min_seconds=135,after_seconds=1)
        self.reel()
        p=self.home/'programme-music'
        p.mkdir(exist_ok=True)
        old=(bytes.fromhex('fffb9000')+bytes(413))*1800
        def register(data,title,bpm):
            checksum=hashlib.sha256(data).hexdigest()
            media=p/(checksum+'.mp3')
            media.write_bytes(data);media.chmod(0o600)
            return f'\n[[signal]]\nchannel="main"\ntitle="{title}"\nbpm={bpm}\nsha256="{checksum}"\n'
        plan='station_owned=true\n'+register(old,"Existing",86)
        if self.case!='baseline':
            plan+=register(self.recording,'Evening signal',self.bpm)
        manifest=self.home/'programme-music.toml'
        manifest.write_text(plan)
        manifest.chmod(0o600)
        await self.air.music.refresh()
        self.assertFalse(self.air.music.error)
        # Restrict today's first signal exactly like an original on the station's reel.
        intro=StationClip("Existing","A","station-song.mp3",50,2,Rotation("original",channels=("main",)),
                          hashlib.sha256(old).hexdigest())
        self.air.breaks=StationBreaks(self.store.audio_dir,[*self.air.breaks.short,intro])
        minute=_kst_ts(18,0)
        ad=self.store.enqueue_segment(channel='main',speaker='station',kind=SegmentKind.SPOT,now=minute,
                                      duration=17.67,title='On the hour',audio_file='station-bumper.mp3')
        self.store.record_station_play(self.store.start_segment(ad["id"],minute), "campaign",minute,None)
        self.store.finish_segment(ad["id"],now=minute+17.67)
        self.now=_kst_ts(18,4)+49.839
        cut=self.now+141.0
        qtime=cut-51.974
        key=self.air._programme_key(self.member,self.now)
        prev=self.store.enqueue_segment(kind=SegmentKind.TRACK,duration=141,now=self.now,
                                         track_id=self.track["id"],speaker="host-a",programme_key=key)
        self.store.start_segment(prev["id"],self.now)
        await self.air.tick()
        self.now=qtime
        synth=self.voice.synthesize
        async def voiced(*args,**opts):
            n,d=await synth(*args,**opts)
            return (n,41.56) if n else (n,d)
        self.voice.synthesize=voiced
        ask=await self.approved_question(actor="host-a",channel='main',ask_guest="guest-c",consent=True,
                                         text="그때 문 뒤에 누가 있다고 생각했어요?")
        self.assertIsNotNone(ask)
        self.now=cut+30.059
        self.store.finish_segment(prev["id"],now=cut)
        opened=self.now
        self.assertIsNotNone(self.store.next_queued("main"))
        before=self.air._available_signal(self.member,self.config.station,self.now,key,preparing=True)
        app=RadioWorker(self.store,self.config,TrackSearcher(self.store,allow_youtube=False,allow_live_network=False),self.air)
        response=await app.call('lane_call',{"tool":"radio_status","arguments":{"channel":"main"},"caller":{"kind":"keeper","name":"host-a"}})
        self.assertFalse(response.get("isError"),response)
        status=response["structuredContent"]["channel"]["programme_music"]
        await self.air.tick()
        start=self.store.current_segment("main")
        r=dict(case=self.case,applied=self.bpm,ask_seconds=41.56,from_cut=round(opened-cut,3),eligible=before.title if before else None,
               started=start['title'] if start else None,after_start=round(start['ends_at']-opened,4)if start else None,
               held_s=round(qtime+180-opened,3),ready=None,handover_s=None,guest_start=None)
        r["role_visible"]="panel_signal" in status
        r["signal"]=status.get("signal")
        r["reported"]=status.get("panel_signal")
        if self.case in ("reply","not_enough"):
            self.assertIsNotNone(start)
            self.now=opened+21.117
            reply_length=64.682313 if self.case=="reply" else 41.56
            async def guest_take(*args,**opts):
                n,d=await synth(*args,**opts)
                return (n,reply_length) if n else (n,d)
            self.voice.synthesize=guest_take
            r["reply_seconds"]=reply_length
            r["admissions_s"]=round(self.now-qtime,4)
            response=await self.air.panel_reply(actor="guest-c",ask_id=ask["id"],decision="accept",consent=True,
                                                submit_for_review=True,text="바깥의 사람이 문고리를 잡았을 때 의자 소리가 멎었어요.")
            event,=self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                         (response["script_id"],)).fetchone()
            await self.air.scripts.review("editor",response["script_id"],1,Verdict.APPROVE,"멎은 의자 소리를 짚어 질문 너머의 움직임을 더합니다.",None,event,None)
            r['ready']=round(self.now-opened,4)
            await self.air.tick()
            now=self.store.current_segment("main")
            if now and now["id"]==start["id"]:
                self.now=now["ends_at"]
                await self.air.tick()
                now=self.store.current_segment("main")
            if now:
                r["mic"]=now["speaker"]
                r["handover_s"]=round(now["started_at"]-opened,4)
                r["delay_s"]=round(r["handover_s"]-r["ready"],4)
                self.now=now["ends_at"]
                await self.air.tick()
                guest=self.store.current_segment("main")
                if guest and guest["is_panel"]:
                    r["guest_start"]=round(guest["started_at"]-opened,4)
        else:
            self.now=qtime+180.002
            await self.air.tick()
            r["deadline_ask"]=self.store.get_panel_ask(ask["id"])["state"]
        print("Observed "+json.dumps(r),flush=True)
        self.dest.write_text(json.dumps(r,indent=1))
        self.assertEqual(r["role_visible"],version=="change")
        if version=="change":self.assertEqual((r["reported"] or {}).get("title"),r["eligible"])
        if self.case=='baseline':
            self.assertIsNone(start)
        else:
            self.assertEqual(start["title"],"Evening signal")
            self.assertAlmostEqual(r["after_start"],r["held_s"],places=2)
        if self.case in ("reply","not_enough"):
            self.assertEqual(r.get('mic'),"host-a")
            if self.case=="reply":
                self.assertTrue(0<=r.get("delay_s")<=60/self.bpm+0.001)
            else:
                self.assertAlmostEqual(r["handover_s"],r["held_s"],places=2)
            self.assertIsNotNone(r["guest_start"])
        else:self.assertEqual(r["deadline_ask"],"withdrawn")

def simulate(bpm,recording,folder):
    suite=unittest.TestSuite()
    for case in ("baseline","added","reply","not_enough"):
        each=SignalWait("runTest")
        each.case=case
        each.bpm=bpm
        each.recording=recording
        each.dest=folder/(version+"-"+case+".json")
        suite.addTest(each)
    result=unittest.TextTestRunner(verbosity=2).run(suite)
    return result.wasSuccessful() and not result.skipped

if not simulate(96.0,(bytes.fromhex("fffb9000")+bytes(413))*4594,Path(name)):raise SystemExit(1)
