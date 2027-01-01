"""Use only durations and approved synthetic copy. No live presenter identifiers."""
import json, sys, unittest
from pathlib import Path
from zipfile import ZipFile
sys.path.insert(0,str(Path("addons/tests").resolve()))
from test_radio_daily_studio import DailyTests
from models import Delivery, SegmentStatus
from script_desk import Verdict
version,folder=sys.argv[1:]
states=[]
class Walk(DailyTests):
    async def approve(self, words, span, **kw):
        voice=self.voice.synthesize
        async def sized(*args,**kwargs):
            audio,_=await voice(*args,**kwargs)
            return audio,span
        self.voice.synthesize=sized
        draft=await self.air.speak(actor="host-a", channel="main", consent=True, delivery=Delivery.SCRIPTED,
                                   text=words, **kw)
        script=draft["script_id"]
        desk=self.air.scripts
        grant=desk._get(script)["review_event_id"]
        await desk.review("news-ed",script,1,Verdict.APPROVE,None,None,grant,lambda:None)
        await self.air.tick()
        self.voice.synthesize=voice
        return desk._get(script)["voice_segment_id"]
    async def measure(self,phase,expected):
        await self.refresh()
        with ZipFile(self.output/(self.day+".zip")) as source:
            has="solo.csv" in source.namelist()
            for name in source.namelist():
                page=source.read(name)
                self.assertNotIn(b"secret-solo",page)
        row=self.csv("solo")[1][5:] if has else None
        result=dict(stage=phase,exported=has,entry=row)
        print("Observed "+json.dumps(result),flush=True)
        states.append(result)
        self.assertEqual(row,expected if version=="change" else None)
    async def runTest(self):
        self.enable()
        self.station.write_text(self.schedule.replace('host = "host-a"\npanelists = ["guest-c", "guest-d"]','host = "host-a"'))
        self.cfg.reload_strict()
        brief=(await self.call(args={"action":"brief",**self.slot}))["structuredContent"]
        plan=(await self.call(args={"action":"prepare",**self.slot,"body":"짧은 메모",
             "brief_revision":brief["brief_revision"],"story_after_songs":3}))["structuredContent"]
        zero=["3","0","0",""]
        await self.measure("planned",zero)
        first=await self.approve("낡은 우체통에 답장이 있어요.",55.76)
        self.clock.advance(55.75)
        await self.measure("10ms before end",zero)
        self.clock.advance(.02)
        await self.air.tick()
        done=["3","1","55.76","18:10:00"]
        await self.measure("complete",done)
        db=self.store.db
        original=db.execute("select programme_key from segments where id=?",(first,)).fetchone()[0]
        db.execute("update segments set programme_key=? where id=?",("secret-solo",first))
        await self.measure("wrong booking",zero)
        db.execute("update segments set programme_key=? where id=?",(original,first))
        db.execute("insert into newsroom_host_reads (segment_id,shift_id) values (?,?)",(first,"secret-solo"))
        await self.measure("newsroom read",zero)
        db.execute("delete from newsroom_host_reads where segment_id=?",(first,))
        short=await self.approve("집으로 배달될 때는 밤이었죠.",11.11)
        self.clock.advance(4)
        self.store.finish_segment(short,SegmentStatus.SKIPPED,self.clock())
        await self.measure("interrupted",done)
        nxt=await self.approve("늦은 밤에 편지를 읽습니다.",15.125)
        self.clock.advance(15.125)
        await self.air.tick()
        await self.measure("another complete",["3","2","70.885","18:10:00"])
        await self.call(args={"action":"withdraw_brief",**self.slot,"brief_revision":plan["brief_revision"]})
        await self.measure("after withdrawal",["","2","70.885","18:10:00"])
        self.clock.advance(7200)
        await self.air.tick()
        await self.measure("after show",["","2","70.885","18:10:00"])
suite=unittest.TestSuite([Walk("runTest")])
result=unittest.TextTestRunner(verbosity=2).run(suite)
Path(folder,version+"-solo.json").write_text(json.dumps(states))
if not result.wasSuccessful() or result.skipped:raise SystemExit(1)
