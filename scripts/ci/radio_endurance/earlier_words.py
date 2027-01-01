"""Match only words in the current presenter draft. No real recordings or production copy."""
import json,sys,unittest
from pathlib import Path
sys.path.insert(0,str(Path("addons/tests").resolve()))
from test_radio_desk_host_notes import HostNotes,EDITOR
version,directory=sys.argv[1:]
checks=[]
class Compare(HostNotes):
    async def runTest(self):
        await self.solo_brief()
        ids=[]
        phrase="우표 보관함"
        for i in range(12):
            if i==0:words="문을 엽니다."
            elif i==2:words="우표 보관함에는 마른 꽃잎도 있었어요."
            else:words=f"작은 이야기 {i}번째입니다."
            ref=await self.draft(text=words,track_id=None)
            await self.review(EDITOR,**ref,decision="approve",feedback="private production note")
            await self.air.tick()
            v=self.store.current_segment()
            self.now=v["ends_at"]
            await self.air.tick()
            ids.append(dict(self.store.db.execute("select * from segments where id=?",(v["id"],)).fetchone()))
            self.assertEqual(ids[-1]["status"],"finished")
        self.now=ids[2]["ends_at"]+2805.368
        self.assertEqual(len(ids[3:]),9)
        draft=await self.draft(text="그 우표 보관함, 구석에 비밀도 있대요.",track_id=None)
        grant=self.event(draft)
        full=await self.call(EDITOR,"radio_scripts",grant=grant)
        self.assertNotIn(phrase,str(full["recent_host_lines"]))
        self.assertEqual(len(full["recent_host_lines"]["lines"]),3)
        async def read():
            args=dict(tool="radio_scripts",arguments=dict(webhook_event_id=grant,aired_phrase=phrase),
                      webhook_event_id=grant,caller=dict(kind="keeper",name=EDITOR))
            result=await self.worker.call("lane_call",args)
            v=result["structuredContent"]
            line=v.get("earlier_wording")
            return v,line
        v,h=await read()
        out=dict(intervening=9,elapsed=round(self.now-ids[2]["ends_at"],3),keyword=bool(h),
                 previous_end_matches=bool(h and h.get("ended_at")==ids[2]["ends_at"]),
                 words_match=bool(h and h.get("aired_text")==ids[2]["text"]))
        checks.append(out)
        print("Observed "+json.dumps(out),flush=True)
        self.assertEqual(out["keyword"],version=="change")
        if version=="parent":return
        self.assertTrue(out["words_match"] and out["previous_end_matches"])
        self.assertNotIn("private production note",str(v))
        self.assertEqual(set(h),{"aired_text","ended_at"})
        self.assertNotIn("history",v)
        self.assertNotIn("earlier_wording",str(self.air.public_on_air("main")))
        db=self.store.db
        old=ids[2]
        out["suppressed"]=[]
        for field,replacement in (("is_panel",1),("station_fill",1),("standby_fill",1),("thread_id","a"*64),
                                  ("audio_file",""),("status","skipped"),("ends_at",old["ends_at"]-1)):
            db.execute("update segments set "+field+"=? where id=?",(replacement,old["id"]))
            self.assertIsNone((await read())[1],field)
            out["suppressed"].append(field)
            db.execute("update segments set "+field+"=? where id=?",(old[field],old["id"]))
            self.assertEqual((await read())[1],h,field)
        self.assertIsNotNone((await read())[1])
        db.execute("update segments set programme_key=? where id=?",("b"*64,ids[4]["id"]))
        self.assertIsNone((await read())[1])
        out["suppressed"].append("other programme")
        print("Observed "+json.dumps(out["suppressed"]),flush=True)
suite=unittest.TestSuite([Compare("runTest")])
res=unittest.TextTestRunner(verbosity=2).run(suite)
Path(directory,version+"-earlier.json").write_text(json.dumps(checks))
if not res.wasSuccessful() or res.skipped:raise SystemExit(1)
