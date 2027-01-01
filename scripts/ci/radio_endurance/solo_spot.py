"""Clock, approval and extra copy in a private station with no imported broadcast material."""
import json,sys,unittest
from pathlib import Path
sys.path.insert(0,str(Path("addons/tests").resolve()))
from test_radio_show_songs import DiscussionTiming,desk,reserve,StationClip,Rotation,StationBreaks

version,folder=sys.argv[1:]
rows=[]
class Trial(DiscussionTiming):
    async def runTest(self):
        at=reserve._kst_ts(16,30)
        room=96.475067 if self.case!="overrun" else 40.98
        self.now=at-room-self.track["seconds"]-6
        clip=StationClip("Booked","Ad","ad.mp3" if self.case=="invalid_ad" else "station-ad.mp3",15.130998,None,
                         Rotation("ad",minute=30,start=at,end=at+480,channels=("main",)))
        other=StationClip("Theme","Intro","station-theme.mp3",37,6,
                         Rotation("original",channels=("cinema",)),"a"*64)
        for item in (clip,other):
            (self.store.audio_dir/item.filename).write_bytes(b"ID3"+bytes(512))
        self.air.breaks=StationBreaks(self.store.audio_dir,[clip,other])
        self.cfg.write_text(desk.STATION.replace("[station]","[station]\ntimed_minutes = [0, 30]\none_song_ahead = true"))
        self.cfg_live.reload_strict()
        self.air.wired_outputs.add("mic-host-a")
        intro=await self.draft(text="같이 들어요. {song}.")
        await self.review(desk.EDITOR,**intro,decision="approve",feedback="소개")
        await self.air.tick()
        track=await self.next_daily_item()
        self.assertAlmostEqual(track["ends_at"],at-room,places=4)
        voice=self.voice.synthesize
        length=40.98
        async def fixed(*args,**kwargs):
            name,seconds=await voice(*args,**kwargs)
            return name,length if name else seconds
        self.voice.synthesize=fixed
        ref=await self.draft(track_id=None,text="A cup in the window.")
        queued=await self.review(desk.EDITOR,**ref,decision="approve",feedback="First")
        if self.case=="listener":
            self.store.add_listener_request(channel="main",listener_name="sample",query_text="mail",now=self.now)
        if self.case=="withdrawn_file":
            file=self.store.get_segment(queued["voice_segment_id"])["audio_file"]
            (self.store.audio_dir/file).unlink()
        before=await self.call("host-a","radio_status",channel="main")
        shown=before["my_active_shift"]["next_break"].get("after_solo")
        self.assertEqual(shown,(await self.next_discussion()).get("after_solo"))
        if self.case in ("listener","withdrawn_file","invalid_ad") or version=="parent":
            self.assertIsNone(shown)
        else:
            self.assertEqual(shown,dict(notice_at=at,seconds_before_notice=55 if self.case=="room" else 0))
        r=dict(case=self.case,voice=length,cut_to_notice=room,margin=shown.get("seconds_before_notice")if shown else None)
        if self.case=="room":
            # Submit an independently approved follow-up only after seeing room.
            if shown:
                length=55.0
                nxt=await self.draft(track_id=None,text="Steam fades from the other cup.")
                self.assertNotIn("after_solo",await self.next_discussion())
                more=await self.review(desk.EDITOR,**nxt,decision="approve",feedback="Next")
                self.assertNotIn("after_solo",await self.next_discussion())
            out=await self.next_daily_item()
            self.assertEqual(out["id"],queued["voice_segment_id"])
            r["first_end_before_ad"]=round(at-out["ends_at"],6)
            r["extra_on_air"]=0
            if shown:
                out=await self.next_daily_item()
                self.assertEqual(out["id"],more["voice_segment_id"])
                r["extra_on_air"]=out["duration"]
            r["end_before_ad"]=round(at-out["ends_at"],6)
            self.assertGreater(r["end_before_ad"],0)
            self.now=at
            await self.air.tick()
            ad=self.store.current_segment("main")
            self.assertEqual(ad["title"],"Booked")
            r["ad_delay"]=ad["started_at"]-at
            self.assertEqual(r["ad_delay"],0)
        rows.append(r)
        print("MEASURE",json.dumps(r),flush=True)
suite=unittest.TestSuite()
for case in ["room","overrun","listener","withdrawn_file","invalid_ad"]:
    t=Trial("runTest");t.case=case;suite.addTest(t)
res=unittest.TextTestRunner(verbosity=2).run(suite)
Path(folder,version+"-notice.json").write_text(json.dumps(rows))
if res.skipped or not res.wasSuccessful():raise SystemExit(1)
