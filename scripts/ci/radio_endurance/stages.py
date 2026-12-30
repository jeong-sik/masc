"""Follow delivery, the real script desk and queue in an isolated station with a fake clock."""
import json,sys,unittest
from pathlib import Path
from zipfile import ZipFile
out,tag=Path(sys.argv[1]),sys.argv[2]
sys.path.insert(0,str(Path("addons/tests").resolve()))
from test_radio_daily_studio import DailyTests
from models import Delivery
from script_desk import Verdict
import daily_studio

class Example(DailyTests):
    async def runTest(self):
        self.enable()
        self.station.write_text(self.schedule.replace("Evening Talk","첫차보다 먼저").replace("Lounge Hour","새벽 라운지"))
        self.cfg.reload_strict()
        db=self.store.db
        desk=self.air.scripts
        start=self.clock()
        await self.air.speak(actor="host-a",channel="main",consent=True,delivery=Delivery.AD_LIB,text="이야기에 앞서 잠깐 소식 전합니다.")
        draft=await self.air.speak(actor="host-a",channel="main",consent=True,delivery=Delivery.SCRIPTED,
                                   text="EARLY-VERSION-NEVER-ON-AIR")
        sid=draft["script_id"]
        def deliver(v,seconds):
            stamp=self.clock.advance(seconds)
            grant=desk._get(sid)["review_event_id"]
            self.store.mark_signal_delivered(v["delivery"]["delivery_id"],grant,stamp)
            return grant
        g1=deliver(draft,.125)
        self.clock.advance(.25)
        await desk.review("news-ed",sid,1,Verdict.REVISE,"출처가 적용되는 시점을 알려 주세요.",None,g1,lambda: None)
        self.clock.advance(.125)
        first=desk.revise("host-a",sid,1,"지금 시간표는 아니고요. 그 겨울엔 환승할 때 뛸 필요가 없어졌대요.",True,None)
        submitted=self.clock()
        assert first["revision"]==2
        g2=deliver(first,.125)
        self.clock.advance(.25)
        made=self.clock()
        final=desk.redispatch("host-a",sid,2,first["delivery"]["delivery_id"])
        g3=deliver(final,.25)
        delivered=self.clock()
        self.assertEqual(len({g1,g2,g3}),3)
        self.clock.advance(1.875)
        # Cost of the synchronous call includes this fake synthesis delay.
        original=self.voice.synthesize
        async def render(speaker,text,*,key,language="ko"):
            self.clock.advance(.375)
            return await original(speaker,text,key=key,language=language)
        self.voice.synthesize=render
        approved=await desk.review("news-ed",sid,2,Verdict.APPROVE,"방송에서 적용 시점을 밝혔습니다.",None,g3,lambda: None)
        queued=self.clock()
        self.assertEqual(self.store.next_queued("main")["id"],approved["voice_segment_id"])
        self.clock.advance(start+8-self.clock())
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"],approved["voice_segment_id"])
        began=self.clock()
        await self.refresh()
        assert len(self.csv("spoken"))==2
        self.clock.advance(8)
        await self.air.tick()
        previous=db.total_changes
        edition=await self.refresh()
        self.assertEqual(db.total_changes,previous)
        sheet=self.csv("spoken")
        self.assertEqual(len(sheet),3)
        self.assertIn("환승",sheet[1][5])
        self.assertNotIn("EARLY-VERSION",str(sheet))
        filename=out/(tag+".zip")
        filename.write_bytes((self.output/(self.day+".zip")).read_bytes())
        with ZipFile(filename) as bundle:
            self.assertIsNone(bundle.testzip())
            for f in bundle.namelist():
                raw=bundle.read(f)
                assert all(n.encode() not in raw for n in [sid,g1,g2,g3,"EARLY-VERSION-NEVER-ON-AIR"]),f
            (out/(tag+"-archived.html")).write_bytes(bundle.read("index.html"))
            (out/(tag+".csv")).write_bytes(bundle.read("spoken.csv"))
        html=(self.output/"index.html").read_bytes()
        assert all(n.encode() not in html for n in [sid,g1,g2,g3,"EARLY-VERSION-NEVER-ON-AIR"])
        (out/(tag+".html")).write_bytes(html)
        delta=[made-submitted,delivered-made,queued-delivered,began-queued]
        data=dict(version=tag,receipts=3,first_version=1,final=2,private=True,changes=db.total_changes-previous,
                  measured_seconds=delta,submitted=submitted,created=made,delivery=delivered,queued=queued,began=began,rows=sheet[1:],checks={})
        self.assertEqual(delta,[.375,.25,2.25,4.625])
        if tag=="before":
            self.assertEqual(len(sheet[1]),8)
        else:
            self.assertEqual([float(v) for v in sheet[1][8:]],[2,*delta])
            self.assertEqual(sheet[2][8:],["","","","",""])
            self.assertEqual(sum(map(float,sheet[1][9:])),began-submitted)
            def probe(case,sql,args,want):
                db.execute("SAVEPOINT change")
                try:
                    db.execute(sql,args)
                    items,_=daily_studio.ledger(db,edition)
                    from daily_page import _presenter_timing
                    copies=[item for item in items if item["words"] and "환승" in item["words"]]
                    assert len(copies)==1,case
                    _,got=_presenter_timing(copies[0])
                    assert got==want,(case,got,want)
                    data["checks"][case]=list(got)
                finally:
                    db.execute("ROLLBACK TO change")
                    db.execute("RELEASE change")
            partial=(2,None,None,None,4.625)
            absent=(None,)*5
            for key,expression in [
                ("late","delivered_at=delivered_at+5"),
                ("withdrawn","receipt_id='superseded'"),("failed","terminal_error='test'"),
                ("moved","delivered_at=created_at-0.001"),("wrong_version","payload_json=json_set(payload_json,'$.revision',1)"),
                ("wrong_channel","payload_json=json_set(payload_json,'$.channel','lounge')"),
                ("wrong_document","payload_json=json_set(payload_json,'$.script_id','unused')"),
                ("malformed","payload_json='not a document'"),("wrong_binding","binding='other'")]:
                probe(key,"UPDATE signals SET "+expression+" WHERE receipt_id=?",(g3,),partial)
            probe("duplicate","UPDATE signals SET receipt_id=? WHERE receipt_id=?",(g3,g2),partial)
            for key,field in [("request","request_id"),("guest","panel_reply"),("news","newsroom")]:
                probe(key,"UPDATE radio_script_versions SET copy_json=json_set(copy_json,?,'private') WHERE script_id=? AND revision=2",("$."+field,sid),absent)
            vid=approved["voice_segment_id"]
            probe("other_voice","UPDATE segments SET speaker='host-b' WHERE id=?",(vid,),absent)
            probe("clock_back","UPDATE segments SET created_at=started_at+1 WHERE id=?",(vid,),absent)
            probe("later_submission","UPDATE radio_script_versions SET submitted_at=reviewed_at+1 WHERE script_id=? AND revision=2",(sid,),absent)
            probe("stopped_wait","UPDATE segments SET started_at=created_at WHERE id=?",(vid,),(2,.375,.25,2.25,0.0))
        print(json.dumps(data,ensure_ascii=False))
        (out/(tag+".json")).write_text(json.dumps(data,indent=2,ensure_ascii=False))
if not unittest.TextTestRunner(verbosity=2).run(Example()).wasSuccessful():sys.exit(1)
