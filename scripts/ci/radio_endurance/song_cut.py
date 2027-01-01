"""Two station-timed schedules. Voice fixtures contain no programme audio."""
import sys, json, unittest
from pathlib import Path
sys.path.insert(0, str(Path("addons/tests").resolve()))
from radio_script_desk_case import ScriptDeskCase, EDITOR, STATION
from models import TrackSource, SignalKind
from patchbay_signal import event_id

version,folder=sys.argv[1:]
logs=[]
class Run(ScriptDeskCase):
    async def first(self):
        await self.exchange(36.10,377,23.18,45.64,94.109)
    async def second(self):
        await self.exchange(39.36,251,34.76,48.66,42.013)
    async def exchange(self,opening,duration,question,answer,wait):
        second=self.store.upsert_track(track_id="KJIHGFEDCBA",source=TrackSource.YOUTUBE,
                                       artist="녹음",title="오후",seconds=duration)["id"]
        self.cfg.write_text(STATION.replace("[station]","[station]\none_song_ahead = true\nreview_prepared_replies = true"))
        self.cfg_live.reload_strict()
        self.air.prepare_panel=True
        self.steer_presenter()
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        generate=self.voice.synthesize
        lengths=iter([opening,question,answer,18])
        async def synth(*args,**kw):
            name,_=await generate(*args,**kw)
            return name,next(lengths)
        self.voice.synthesize=synth
        record=dict(version=version,song=duration,invitation=question,reply=answer)
        logs.append(record)
        intro=await self.draft(track_id=second)
        song=await self.review(EDITOR,**intro,decision="approve")
        offer=await self.draft(track_id=None,text="아까 문이 닫히고도 소리가 남았어요.",ask_guest="guest-c")
        await self.review(EDITOR, **offer, decision="approve", feedback="문 뒤에 남은 소리를 같이 떠올리게 합니다.")
        invite,=(await self.call("guest-c","radio_inbox"))["questions"]
        take=await self.answer_draft(invite,text="그때 객석에서 누가 혼자 박수를 치더라고요.")
        await self.review(EDITOR,**take,decision="approve",feedback="어디에서 어떤 소리가 났는지 들려줍니다.")
        def signals(kind):
            return [s for s in self.store.due_signals(self.now,limit=50,prepare_panel=True)
                     if s["kind"]==kind and s["binding"]=="mic-host-a"]
        def confirm(s):
            self.assertTrue(self.store.begin_signal_delivery(s))
            self.store.mark_signal_delivered(s["id"],event_id("radio",s["return_binding"],s["id"]),self.now)
        notice,=signals(SignalKind.PANEL_REPLY)
        confirm(notice)
        start=await self.story_break(discussion=True)
        self.assertTrue(start["song_reserved"])
        self.assertNotIn("panel_comment",start)
        self.assertEqual((await self.next_daily_item())["id"],song["voice_segment_id"])
        music=await self.next_daily_item()
        self.assertEqual(music["duration"],duration)
        choices=await self.story_break(discussion=True)
        self.assertTrue(choices["script_ready"])
        comment=choices["panel_comment"]
        self.assertEqual(comment["basis"],"prepared")
        cues=signals(SignalKind.BREAK_DUE)
        record.update(prior_option="panel_comment" in start,ready=choices["script_ready"],available=comment["basis"],
                      calls=len(cues),missed="main" in self.air._host_silent_since)
        self.assertFalse(record["missed"])
        self.assertEqual(len(cues),int(version=="change"))
        if cues:
            cue,=cues
            payload=json.loads(cue["payload_json"])
            self.assertTrue(self.air.return_ready(cue,payload,self.now))
            self.assertTrue(self.air.signal_current(cue,payload,self.now))
            self.assertNotIn("guest-c",cue["payload_json"])
            confirm(cue)
            record.update(cue_after_start=cue["created_at"]-music["started_at"],route=cue["return_binding"])
            self.now+=7
            await self.air.tick()
            self.assertFalse(signals(SignalKind.BREAK_DUE))
            draft=await self.call("host-a",**comment["suggested_call"],text="저도 옆자리로 가고 싶어요.",consent=True)
            self.assertEqual(draft["state"],"in_review")
            self.now+=wait
            accepted=await self.review(EDITOR,script_id=draft["script_id"],revision=1,decision="approve")
            record["review_wait"]=wait
        q=await self.next_daily_item()
        a=await self.next_daily_item()
        self.assertAlmostEqual(q["duration"],question,delta=0.000001)
        self.assertAlmostEqual(a["duration"],answer,delta=0.000001)
        self.assertEqual(q["ends_at"],a["started_at"])
        record["before_end_s"]=round(a["ends_at"]-music["started_at"],3)
        record["queued_after_reply"]=len(self.store.queued_segments("main"))
        if cues:
            closing=await self.next_daily_item()
            self.assertEqual(closing["id"],accepted["voice_segment_id"])
            record.update(delay=closing["started_at"]-a["ends_at"],same_thread=closing["thread_id"]==a["thread_id"])
            self.assertTrue(record["same_thread"])
            self.assertEqual(record["delay"],0)
        print("Observed",record,flush=True)

result=unittest.TextTestRunner(verbosity=2).run(unittest.TestSuite([Run("first"),Run("second")]))
Path(folder,version+"-return.json").write_text(json.dumps(logs,indent=2))
if not result.wasSuccessful() or result.skipped:raise SystemExit(1)
