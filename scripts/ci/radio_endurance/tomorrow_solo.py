"""Exercise the dated newsroom API before and after replacing a presenter."""
from pathlib import Path
import json,sys,unittest
sys.path.insert(0,str(Path("addons/tests").resolve()))
from test_radio_day_plan import DayPlanTests
from models import PlaybackMode,Delivery,TrackSource
from script_desk import Verdict
version,folder=sys.argv[1:]
checks=[]
class Desk(DayPlanTests):
    async def runTest(self):
        self.assign(schedule=self.two_shows())
        self.air.wired_outputs.update({"script_review","script-host-a","mic-host-a","return-host-a"})
        first,last=(await self.get())["shows"]
        count=self.threshold
        present=version=="change"
        expect=present and count in (1,2,3)
        rec=dict(request=count,advertised=first.get("story_after_songs_max"),checks=[])
        checks.append(rec)
        self.assertEqual(rec["advertised"],3 if present else None)
        self.assertNotIn("story_after_songs_max",last)
        for what,row,ed,args in (("another editor",first,"news-ed",{}),("another episode",first,"news-cal",{"edition":last["edition"]}),("panel",last,"news-cal",{}),("excerpt",first,"news-cal",{"excerpt":{"unused":1}}),("advice",first,"news-cal",{"music_sources":{}})):
            early=await self.file_from_plan(row,actor=ed,story_after_songs=count,**args)
            self.assertTrue(early["isError"],what)
            rec["checks"].append(what)
        self.store.set_mode(PlaybackMode.OFF)
        self.assertTrue((await self.file_from_plan(first,story_after_songs=count))["isError"])
        rec["checks"].append("off")
        self.store.set_mode(PlaybackMode.LIVE)
        self.assertEqual(self.store.db.execute("select count(*) from programme_briefs").fetchone()[0],0)
        result=await self.file_from_plan(first,story_after_songs=count)
        rec["accepted"]=not result["isError"]
        self.assertEqual(rec["accepted"],expect)
        self.assertFalse(self.store.next_queued("main"))
        self.assertFalse(self.voice.calls)
        if expect:
            self.assertEqual(result["structuredContent"]["preparation"]["story_after_songs"],count)
            self.assertTrue((await self.file_from_plan(first,story_after_songs=2))["isError"])
            self.assertEqual(self.store.db.execute("select count(*) from programme_briefs").fetchone()[0],1)
            self.assertNotIn("story_after_songs_max",(await self.get())["shows"][0])
            self.clock.advance(self.midnight-self.clock()+15)
            await self.air.tick()
            rec["actual"]=[]
            for index in range(count):
                item=self.store.upsert_track(track_id="abcdefghi%02d"%index, source=TrackSource.YOUTUBE,
                                             artist="아침",title="출발"+str(index),seconds=185+index)
                script=(await self.air.speak(actor="host-a",channel="main",delivery=Delivery.SCRIPTED,consent=True,
                        text="새로운 하루를 여는 음악입니다. "+str(index), track_id=item["id"]))["script_id"]
                desk=self.air.scripts
                grant=desk._get(script)["review_event_id"]
                await desk.review("news-ed",script,1,Verdict.APPROVE,None,None,grant,lambda:None)
                await self.air.tick()
                self.clock.advance(8)
                await self.air.tick()
                self.assertEqual(self.store.current_segment()["track_id"],item["id"])
                info=(await self.call("host-a","radio_status",{"channel":"main","discussion":True}))["structuredContent"]
                rec["actual"].append(info["channel"]["next_break"].get("prepare_story",False))
                self.assertNotIn("prepare_story",str(self.air.public_on_air("main")))
                if index+1<count:
                    self.clock.advance(185+index)
                    await self.air.tick()
            self.assertEqual(rec["actual"],[False]*(count-1)+[True])
        print("Observed "+json.dumps(rec),flush=True)
suite=unittest.TestSuite()
for count in (1,2,3,4):
    case=Desk("runTest")
    case.threshold=count
    suite.addTest(case)
result=unittest.TextTestRunner(verbosity=2).run(suite)
Path(folder,version+"-plans.json").write_text(json.dumps(checks))
if not result.wasSuccessful() or result.skipped:raise SystemExit(1)
